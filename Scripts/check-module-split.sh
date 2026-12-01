#!/bin/bash
# Checks that the `PlatformExecutors` module does not depend on the I/O split:
#
# 1. `Sources/PlatformExecutors` has no `ExperimentalIO` trait guards and does not
#    import the I/O modules, so the module is identical with and without the trait.
# 2. The public module interface of `PlatformExecutors` emitted with and without the
#    `ExperimentalIO` trait is identical.
#
# Set SWIFT to the `swift` of the toolchain to build with when it is not on the PATH.
set -euo pipefail
cd "$(dirname "$0")/.."

SWIFT=${SWIFT:-swift}

if grep -rn '#if.*ExperimentalIO' Sources/PlatformExecutors; then
  echo "error: Sources/PlatformExecutors must not mention the ExperimentalIO trait" >&2
  exit 1
fi

if grep -rnE 'import (_AsyncIOCore|AsyncIO)' Sources/PlatformExecutors; then
  echo "error: Sources/PlatformExecutors must not import the I/O modules" >&2
  exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sdk_args=()
if [ "$(uname)" = "Darwin" ]; then
  sdk_args=(-sdk "$(xcrun --show-sdk-path)")
fi

# Builds the package and emits the module interface of PlatformExecutors. The
# interface is emitted by compiling the module directly, because building every
# dependency with library evolution is not supported by swift-collections.
emit_interface() {
  local kind=$1
  shift

  if ! "$SWIFT" build --build-system native --build-path "$work/build-$kind" "$@" \
    > "$work/build-$kind.log" 2>&1; then
    echo "error: the $kind build failed:" >&2
    tail -20 "$work/build-$kind.log" >&2
    exit 1
  fi

  local modules_dir modulemap
  modules_dir=$(dirname "$(find "$work/build-$kind" -name "BasicContainers.swiftmodule" | head -1)")
  modulemap=$(find "$work/build-$kind" -path "*CPlatformExecutors.build*" -name "module.modulemap" | head -1)
  if [ -z "$modulemap" ]; then
    echo "error: the CPlatformExecutors module map was not found in $work/build-$kind" >&2
    exit 1
  fi

  # Compile the trait configuration of the module, so that a stray `#if ExperimentalIO`
  # would change the emitted interface.
  local define_flag=""
  if [ "$kind" = trait ]; then
    define_flag="-D ExperimentalIO"
  fi

  # The feature and availability-macro flags of Package.swift.
  if ! "$SWIFT"c -parse-as-library -emit-module \
    -emit-module-path "$work/PlatformExecutors-$kind.swiftmodule" \
    -emit-module-interface-path "$work/PlatformExecutors-$kind.swiftinterface" \
    -enable-library-evolution \
    -swift-version 6 \
    -module-name PlatformExecutors \
    -package-name swift-platform-executors \
    $define_flag \
    "${sdk_args[@]}" \
    -I "$modules_dir" \
    -Xcc -fmodule-map-file="$modulemap" \
    -enable-upcoming-feature ExistentialAny \
    -enable-upcoming-feature MemberImportVisibility \
    -enable-upcoming-feature InternalImportsByDefault \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-experimental-feature Lifetimes \
    -enable-experimental-feature BuiltinModule \
    -enable-experimental-feature "AvailabilityMacro=SwiftStdlib 6.2:anyAppleOS 26.0" \
    -enable-experimental-feature "AvailabilityMacro=SwiftStdlib 6.3:anyAppleOS 26.4" \
    -enable-experimental-feature "AvailabilityMacro=SwiftStdlib 6.4:anyAppleOS 27.0" \
    -enable-experimental-feature "AvailabilityMacro=SwiftStdlib 6.5:anyAppleOS 9999" \
    -enable-experimental-feature "AvailabilityMacro=SwiftPlatformExecutors 0.1.0:anyAppleOS 26.0" \
    -strict-memory-safety \
    $(find Sources/PlatformExecutors -name "*.swift") \
    > "$work/interface-$kind.log" 2>&1; then
    echo "error: emitting the $kind module interface failed:" >&2
    tail -20 "$work/interface-$kind.log" >&2
    exit 1
  fi
}

emit_interface plain
emit_interface trait --traits ExperimentalIO

if ! diff -u "$work/PlatformExecutors-plain.swiftinterface" "$work/PlatformExecutors-trait.swiftinterface" \
  > "$work/interface.diff"; then
  echo "error: the PlatformExecutors module interface differs with and without the ExperimentalIO trait:" >&2
  cat "$work/interface.diff" >&2
  exit 1
fi

echo "The PlatformExecutors module interface is identical with and without the ExperimentalIO trait."
