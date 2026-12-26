#!/bin/zsh
# 在项目内构建静态库，避免 Homebrew 二进制要求比应用更高的 macOS 版本。
set -eu
cd "${0:A:h:h}/.local/deps"
version=3.6.4
target=${MACOSX_DEPLOYMENT_TARGET:?}
out="openssl-$version-arm64-$target"
if [[ ! -f "$out/lib/libcrypto.a" ]]; then
    archive="openssl-$version.tar.gz"
    work=$(mktemp -d "$PWD/crypto-XXXXXXXX")
    trap 'rm -rf -- "$work"' EXIT
    if [[ ! -f "$archive" ]]; then
        curl -fsSL --proto '=https' "https://github.com/openssl/openssl/releases/download/openssl-$version/$archive" -o "$work/$archive"
        archive="$work/$archive"
    fi
    echo "9bffaa1ad1e07b354c21bd3324ec02fa15579f45a7d0494b3e74bc449b7333ef  $archive" | shasum -a 256 -c - >&2
    tar -xzf "$archive" -C "$work"
    (
        cd "$work/openssl-$version"
        perl Configure darwin64-arm64-cc no-shared no-tests "-mmacosx-version-min=$target" >&2
        make -s -j8 build_generated >&2
        make -s -j8 libcrypto.a >&2
        mkdir -p "$work/dist/lib" "$work/dist/include"
        cp libcrypto.a "$work/dist/lib/"
        cp -R include/openssl "$work/dist/include/"
        cp LICENSE.txt "$work/dist/"
    )
    mv "$work/dist" "$out"
fi
echo "$PWD/$out"
