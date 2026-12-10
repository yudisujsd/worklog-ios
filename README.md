# 工时 2.0 · SwiftUI 原生版

最低 iOS 16，支持 iPhone/iPad。原生 SwiftUI 页面直接连接现有 API： https://103-207-68-48.sslip.io:9449/ 。不是使用 WebView 展示主界面。

## 核心功能

- 今日：有效工时动态圆环、实时收入估算、上下班确认、休息记录、月度数据。
- 记录：打卡及请假列表、补卡、原生编辑表单、删除确认。
- 日历：月份与日期选择、日明细、工作日/周末/节假日分类加班。
- 我的：系统/浅色/深色外观、薪资考勤设置、当月 Excel 报表分享、退出登录。
- 按压弹簧动画、页面进入动画、日期切换动画、原生弹层与触感反馈。
- 登录 Cookie 持久化到设备 Keychain，不保存账号密码；正常校验 HTTPS，未设置证书绕过。
- 工时与工资最终结算由现有服务器负责，沿用晚于18:00扣晚餐30分钟及半小时取整规则。实时收入是估算值。

网页中的成员管理、邀请、备份恢复、推送管理及年度热力图暂未移植。iOS 后台挂起不影响服务器上的打卡记录，但本 App 不承诺后台常驻和原生推送。首次安装需要登录，不继承旧 WebView/Safari 的登录 Cookie。

## 云构建

工程根目录包含 `project.yml`、`WorkLog` 及隐藏的 `.github/workflows/build-ios.yml`。上传仓库后，进入 Actions → Build unsigned WorkLog IPA → Run workflow。工作流使用 macOS runner 与 XcodeGen 生成 Xcode 工程，再编译真机 arm64 目标，上传未签名 IPA。

下载 Artifacts 中的 WorkLog-unsigned-IPA，解压后将 IPA 导入全能签，使用自己的有效证书及匹配描述文件签名。默认 Bundle ID 为 `com.worklog.mobile`；固定 App ID 的描述文件需调整为匹配标识。保持同一标识才能覆盖更新。不要把团队 ID 当作 Bundle ID。

本仓库不含密码、证书或私钥。不要将 `.p12`、`.mobileprovision`、服务器密码上传 GitHub。GitHub macOS runner 的费用与额度以账户和平台规则为准，工作流只手动触发。

## 验证

2.0 已通过 GitHub macOS/Xcode 真机目标编译。编译通过不等于真机交互验证；首次签名安装后应核对登录、打卡、月份切换、表单保存、报表导出及动画。请使用正常账号测试，涉及真实记录的操作会写入服务器。

`AppDelegate.swift` 启动 `WorkLogRootView`，`NativeViews.swift` 和 `DetailViews.swift` 提供原生 UI，`WorkLogStore.swift` 提供 API/Keychain 会话层。旧 `WebViewController.swift` 已从构建源排除。
