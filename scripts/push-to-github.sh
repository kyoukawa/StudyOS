#!/usr/bin/env bash
set -euo pipefail

# StudyOS - 安全初始化并推送至私有 GitHub 仓库（macOS / Linux）
REPO_NAME="${1:-StudyOS}"

if [ ! -f "project.yml" ] || [ ! -f ".gitignore" ]; then
  echo "请在 StudyOS 根目录（包含 project.yml 和 .gitignore）运行此脚本。"
  exit 1
fi

if ! command -v git >/dev/null 2>&1; then
  echo "未检测到 git，请先安装 git。"
  exit 1
fi

# 检查是否误放了证书或密钥文件
if find . -maxdepth 3 \( -name "*.p12" -o -name "*.p8" -o -name "*.mobileprovision" -o -name ".env" \) | grep -q .; then
  echo "警告：检测到证书/密钥文件，已中止提交以防泄露。"
  exit 1
fi

if [ ! -d ".git" ]; then
  git init -b main
fi

git add -A
echo "即将提交的文件列表："
git status --short

if ! git diff --cached --quiet; then
  git commit -m "Initial StudyOS iPadOS SwiftUI v2"
fi

if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  if git remote get-url origin >/dev/null 2>&1; then
    git push -u origin main
  else
    gh repo create "$REPO_NAME" --private --source=. --remote=origin --push
  fi
  echo "已推送完成！可运行以下命令查看云端编译进度："
  echo "  gh run list --limit 3"
else
  echo "本地提交已完成，但未检测到已登录的 GitHub CLI (gh)。"
  echo "请先执行：gh auth login"
  echo "然后再运行：gh repo create ${REPO_NAME} --private --source=. --remote=origin --push"
fi
