#!/bin/zsh
# Picks a toolchain that can compile the app. Every script that calls swift or swiftc goes through it:
#   source scripts/toolchain.sh            in a zsh script: exports DEVELOPER_DIR and SDKROOT when they need to change
#   scripts/toolchain.sh COMMAND ARGS...   runs a command with them (the Python scripts, or `scripts/toolchain.sh swift build`)
# SwiftUI's @State is a macro in the macOS 27 SDK, and its compiler plugin ships only with full Xcode: with the Command Line
# Tools 27.2 alone every @State fails ("plugin for module 'SwiftUIMacros' not found"). So when the selected tools have such an SDK
# and no plugin, the newest Xcode in /Applications that has it is used. `xcode-select` itself is left as it is.
if [[ -z ${FEATHERTUBE_TOOLCHAIN:-} ]]; then
  () {
    emulate -L zsh   # whatever options the sourcing shell has
    local selected=${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null)} plugin=Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib
    local interface=(${SDKROOT:-$selected/SDKs/MacOSX.sdk}/System/Library/Frameworks/SwiftUICore.framework/Modules/SwiftUICore.swiftmodule/arm64e-apple-macos.swiftinterface(N))
    [[ -e $selected/$plugin ]] && return
    (( ${#interface} )) && grep -q 'macro State()' $interface[1] || return 0
    local xcode
    for xcode in /Applications/Xcode*.app/Contents/Developer(NnOn); do
      [[ -e $xcode/$plugin ]] || continue
      export DEVELOPER_DIR=$xcode
      export SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
      return
    done
    print -u2 "The selected Command Line Tools can't compile SwiftUI's @State: their SDK makes it a macro and its plugin comes only with Xcode."
    print -u2 "Install Xcode in /Applications (this script finds it), or point DEVELOPER_DIR at one."
    return 1
  } || { [[ $ZSH_EVAL_CONTEXT == *:file* ]] && return 1; exit 1; }
  export FEATHERTUBE_TOOLCHAIN=1   # scripts call scripts; the first one's choice stands
fi
[[ $ZSH_EVAL_CONTEXT == *:file* ]] || exec "$@"
