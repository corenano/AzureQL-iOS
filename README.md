# AzureQL iOS

青龙面板 iOS 客户端（SwiftUI 原生重写，功能对齐 AzureQL Android 版）。

## 功能
- 面板管理：仪表盘、定时任务、环境变量、订阅、依赖、实时日志
- 脚本管理：代码编辑器（语法高亮）、历史版本对比与恢复、草稿恢复、大文件分段预览
- 多账户与服务器：多服务器保存/切换，账号密码与 OpenAPI 密钥登录
- 安全登录：两步验证、mTLS 客户端证书、私有 CA、Keychain 加密凭据存储
- 备份与恢复：本机 / WebDAV / S3
- 通知与系统日志：通知渠道配置与测试、系统日志按日期查看
- MCP 服务：为 Agent 提供只读查询与受控操作，独立授权与本地审计（脱敏）
- 界面：主题色、深色模式

## 构建
GitHub Actions 云端 Mac 编译（`.github/workflows/build.yml`），产出未签名（ldid ad-hoc）IPA，
通过 SideStore 等侧载工具重签安装。
