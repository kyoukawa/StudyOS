param(
    [string]$RepoName = "StudyOS"
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path "project.yml") -or -not (Test-Path ".gitignore")) {
    Write-Error "请在 StudyOS 根目录（包含 project.yml 和 .gitignore）运行此脚本。"
    exit 1
}

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Error "未检测到 git，请先安装 Git for Windows。"
    exit 1
}

# 安全检查：防止误提交签名证书或密钥
$sensitive = Get-ChildItem -Recurse -Depth 3 -Include "*.p12","*.p8","*.mobileprovision",".env" -ErrorAction SilentlyContinue
if ($sensitive) {
    Write-Error "警告：检测到证书或密钥文件，已中止提交以防泄露。"
    exit 1
}

if (-not (Test-Path ".git")) {
    git init -b main
}

git add -A
Write-Host "即将提交的文件列表：" -ForegroundColor Cyan
git status --short

$hasStaged = git diff --cached --name-only
if ($hasStaged) {
    git commit -m "Initial StudyOS iPadOS SwiftUI v2"
}

$ghInstalled = [bool](Get-Command gh -ErrorAction SilentlyContinue)
$ghAuthed = $false
if ($ghInstalled) {
    gh auth status *> $null
    $ghAuthed = ($LASTEXITCODE -eq 0)
}

if ($ghInstalled -and $ghAuthed) {
    $hasOrigin = $false
    git remote get-url origin *> $null
    if ($LASTEXITCODE -eq 0) { $hasOrigin = $true }

    if ($hasOrigin) {
        git push -u origin main
    } else {
        gh repo create $RepoName --private --source=. --remote=origin --push
    }
    Write-Host "推送完成！运行 gh run list --limit 3 查看 GitHub Actions 编译状态。" -ForegroundColor Green
} else {
    Write-Host "本地提交已完成，但未检测到已登录的 GitHub CLI (gh)。" -ForegroundColor Yellow
    Write-Host "下一步请先执行：gh auth login"
    Write-Host "然后运行：gh repo create $RepoName --private --source=. --remote=origin --push"
}
