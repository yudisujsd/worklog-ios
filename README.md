# 工时 iOS App

只封装工时网页，入口：https://103-207-68-48.sslip.io:9449/ 。最低 iOS 16，支持 iPhone / iPad。

本工程不含任何服务器密码、GitHub 密码、证书或私钥。App 内使用工时系统自己的账号登录。

## 第一步：上传 GitHub

1. 自己登录 GitHub，新建仓库，例如 `worklog-ios`（建议 Private）。
2. 解压工程压缩包，打开 `worklog-ios-package` 文件夹。
3. 在仓库首页选择 **Add file → Upload files**，上传该文件夹里面的内容。仓库根目录应直接包含 `project.yml`、`WorkLog` 文件夹和 `README.md`，不要再套一层文件夹。
4. **务必上传隐藏目录 `.github`**，其中含构建配置。Windows 文件资源管理器可启用“查看 → 显示 → 隐藏的项目”。不要只上传这个 ZIP，GitHub 不会自动解压运行。
5. 如果网页拖拽没有上传 `.github`，在 GitHub 选择 **Add file → Create new file**，文件名输入 `.github/workflows/build-ios.yml`，将工程里同名文件全文复制进去，然后 Commit changes。
6. 确认仓库页面可打开 `.github/workflows/build-ios.yml`。

也可在本地安装 Git 后，在工程目录执行以下命令（把 YOUR_REPOSITORY 替换为仓库链接；通过 GitHub 官方浏览器授权，不要把密码写进命令）：

```sh
git init
git add .
git commit -m "Add WorkLog iOS app"
git branch -M main
git remote add origin YOUR_REPOSITORY
git push -u origin main
```

## 第二步：云构建 IPA

1. 打开仓库的 **Actions** 页面。若 GitHub 要求启用工作流，点击启用。
2. 选择 **Build unsigned WorkLog IPA**。
3. 点击 **Run workflow → Run workflow**。
4. 等待任务结束，出现绿色对勾后，打开该次运行。
5. 在页面下方 **Artifacts** 下载 **WorkLog-unsigned-IPA**。
6. 解压下载包，获得 `WorkLog-unsigned.ipa` 和校验文件。若失败，请保留 Actions 的错误日志用于定位。

构建使用 GitHub 的 macOS runner，额度和费用以你的账户及 GitHub 当时规则为准。本工程不会自动触发 push 构建，仅手动运行时构建。

## 第三步：用全能签签名安装

1. 将 `WorkLog-unsigned.ipa` 导入手机全能签。
2. 选择自己的证书和与之匹配的描述文件，按需调整 Bundle ID，然后签名安装。
3. 默认 Bundle ID 为 `com.worklog.mobile`。若描述文件只允许固定 App ID，签名时需要改成匹配的标识。不要把团队 ID 当成 Bundle ID。
4. 未签名 IPA 无法直接安装。签名工具显示“证书有效、支持本机”仅代表当时检查结果，最终能否安装仍取决于证书、描述文件、设备范围和 Apple 校验状态。

## 功能和限制

- WebKit 持久化数据存储：保持 Cookie 登录；首次安装需要重新登录，不能继承 Safari 的 Cookie。
- 同站点页面留在 App 内；外部 HTTP/HTTPS 链接使用系统浏览器打开。
- 加载提示、下拉刷新、错误重试、网页进程终止后自动重载。
- 使用 WebKit 下载会话导出报表，完成后弹出“存储到文件”选择器。
- 使用标准 HTTPS 校验，无忽略证书错误逻辑，也没有放宽 ATS。入口使用与当前证书匹配的域名，不是裸 IP。
- 后台挂起由 iOS 管理，不提供后台持续执行或原生推送。工时的真实结算与记录由服务器负责。
- 页面由服务器提供，页面更新通常不用重装。更换入口需修改 `WorkLog/WebViewController.swift` 中的 `home`。
- 包内 App 图标已生成；启动时显示系统背景，随后显示网页。没有广告和第三方统计 SDK。
- 若服务器续期失败或域名不再可用，需修复 HTTPS 服务后才能连接。

## 验证状态

本交付环境为 Windows，已校验文件结构、Info.plist、图标及云构建打包逻辑，并验证入口 HTTPS 正常。尚未在 Xcode 编译或 iPhone 真机测试；首次 GitHub Actions 构建是编译验证步骤，不能将工程包称作已经构建成功的 IPA。
