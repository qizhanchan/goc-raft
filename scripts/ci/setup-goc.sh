#!/bin/bash
# Installs LLVM 22 and a released goc on a GitHub runner (Ubuntu 24.04 x86-64
# or macOS 15 arm64), and puts both on the PATH of the later steps.
set -euo pipefail
version=0.1.1
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) target=linux-amd64 sum=45beb54364d25dd4974e8fffc8f3b06103ec0d9b53de91dffc26794cf88f53fe ;;
  Darwin-arm64) target=darwin-arm64 sum=b10172eba914868e790403e3089ba07b6e2c2c6a5c85ebf7c659fa9e308bae99 ;;
  *) echo "no released goc for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
if [ "$(uname -s)" = Linux ]; then
  curl -fsSL --retry 5 https://apt.llvm.org/llvm-snapshot.gpg.key | sudo gpg --dearmor --yes -o /usr/share/keyrings/llvm.gpg
  echo "deb [signed-by=/usr/share/keyrings/llvm.gpg] http://apt.llvm.org/noble/ llvm-toolchain-noble-22 main" |
    sudo tee /etc/apt/sources.list.d/llvm.list >/dev/null
  sudo apt-get -o Acquire::Retries=5 update -q
  sudo apt-get -o Acquire::Retries=5 install -yq --no-install-recommends build-essential pkg-config \
    zlib1g-dev libzstd-dev libxml2-dev clang-22 lld-22 llvm-22 llvm-22-dev libclang-22-dev libclang-rt-22-dev libc++-22-dev libc++abi-22-dev
  llvm=/usr/lib/llvm-22
else
  HOMEBREW_NO_AUTO_UPDATE=1 brew install -q llvm@22 pkgconf || brew install llvm@22 pkgconf
  llvm=$(brew --prefix llvm@22)
fi
dir=${RUNNER_TEMP:-/tmp}/goc
mkdir -p "$dir"
curl -fsSL --retry 5 -o "$dir/goc.tar.gz" "https://github.com/qizhanchan/goc/releases/download/v$version/goc-v$version-$target.tar.gz"
echo "$sum  $dir/goc.tar.gz" | shasum -a 256 -c -
tar -xzf "$dir/goc.tar.gz" -C "$dir" --strip-components=1
echo "GOC_LLVM_DIR=$llvm" >>"$GITHUB_ENV"
echo "$llvm/bin" >>"$GITHUB_PATH"
echo "$dir/bin" >>"$GITHUB_PATH"
GOC_LLVM_DIR=$llvm "$dir/bin/goc" version
