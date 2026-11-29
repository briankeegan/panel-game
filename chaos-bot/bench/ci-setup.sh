#!/bin/bash
# The runner's tools for a game (the workflow's "xvfb, love, clang" step, one copy here -- the workflow file is held under GitHub's 512 KB):
# xvfb, libfuse2 and clang from apt, and love 12.0 (its AppImage, cached at /tmp/love.tar.gz by the workflow) unpacked to ~/love2d.
APT="-o Acquire::Retries=3 -o Acquire::http::Timeout=30 -o DPkg::Lock::Timeout=120"
for i in 1 2 3; do timeout 240 sudo apt-get $APT update && timeout 240 sudo apt-get $APT install -y libfuse2 xvfb clang && break; sleep 10; done
mkdir -p ~/love2d
[ -s /tmp/love.tar.gz ] || for i in 1 2 3 4 5 6; do curl -fsSL "https://github.com/panel-attack/panel-game/releases/download/love2d-12.0/love-12.0-linux-x86_64.tar.gz" -o /tmp/love.tar.gz && break; sleep $((i * 15)); done
tar -xzf /tmp/love.tar.gz -C ~/love2d
mv ~/love2d/*.AppImage ~/love2d/love.AppImage
chmod +x ~/love2d/love.AppImage
