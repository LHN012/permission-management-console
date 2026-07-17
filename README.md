# Permission Management Console

一个运行在 Windows 本机的多项目管理控制台，用于集中登记、启动、停止和观察 Spring Boot、独立 JAR、Tomcat、Nginx 等本地服务。

管理台提供浏览器界面，但不依赖 Node.js 或前端构建工具。Java 负责本地 HTTP 服务，PowerShell 负责项目进程、端口、配置和日志操作。

> 本项目定位为本机开发与运维辅助工具。默认仅监听 `127.0.0.1`，未提供登录和权限认证，请勿直接暴露到公网。

## 功能特性

- 集中管理多个本地项目及其运行方式。
- 启动、停止项目，并查看运行状态、PID 和日志。
- 扫描 Java、Vue、Python 等进程的本机监听端口。
- 查看端口占用者，区分本项目、其他项目和外部进程。
- 编辑标准权限项目的 `application.properties`。
- 管理公共启动 JAR，支持为项目切换运行模板。
- 支持标准权限项目、独立 JAR 项目、自定义脚本项目三种接入方式。
- 提供启动自检、映射校验和自动化冒烟测试。

## 运行环境

- Windows 10 / 11 或 Windows Server。
- Windows PowerShell 5.1 或更高版本。
- JDK 14 或更高版本，首次运行或源码变化后需要 `javac`。
- 任意现代浏览器。

管理台会依次从 `manager.javaPath`、`JAVA_HOME`、`JDK_HOME`、`PATH` 和常见 JDK 安装目录查找可用 Java。

## 快速开始

### 1. 克隆仓库

```powershell
git clone https://github.com/<your-account>/permission-management-console.git
cd permission-management-console
```

### 2. 创建本机配置

仓库只提交脱敏模板，真实项目映射不会进入 Git：

```powershell
Copy-Item .\project-mapping.example.json .\project-mapping.json
```

如需修改管理台端口、Java 路径或运行目录，请编辑本机的 `project-mapping.json`。

### 3. 启动管理台

双击或在终端执行：

```bat
launch-manager.cmd
```

也可以直接运行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\server\run-dashboard.ps1
```

启动成功后会自动打开：

```text
http://127.0.0.1:18600/
```

首次使用可以在页面中先导入启动 JAR，再通过“新增项目”登记要管理的服务。

## 项目接入方式

| 运行方式 | 需要录入 | 启动方式 | 启动确认 |
| --- | --- | --- | --- |
| 标准权限项目 | 运行模板 JAR、外部配置文件、端口 | `java -jar` 并指定外部配置 | 监视录入端口 |
| 独立 JAR 项目 | 可执行 JAR、端口 | 直接执行 `java -jar` | 监视录入端口 |
| 自定义脚本项目 | 外部启动脚本、可选停止脚本、监视端口 | 执行 `.ps1`、`.cmd` 或 `.bat` | 监视录入端口 |

自定义脚本项目直接引用外部脚本，不会把脚本或通用配置复制进本仓库。启动脚本可以保持前台运行，也可以在拉起后台服务后退出；管理台会继续等待监视端口开始监听，并记录实际监听进程的 PID。

如果 Nginx 等服务监听多个端口，只需录入其中一个启动后稳定监听的端口用于监视，不需要登记所有端口。

### Tomcat 示例

- 启动脚本：`D:\apps\tomcat\bin\startup.bat`
- 停止脚本：`D:\apps\tomcat\bin\shutdown.bat`
- 监视端口：Tomcat Connector 使用的端口，例如 `8080`

### Nginx 示例

建议在 Nginx 目录外准备启动和停止脚本：

```bat
:: start-nginx.cmd
@echo off
cd /d D:\apps\nginx
start "" nginx.exe
```

```bat
:: stop-nginx.cmd
@echo off
cd /d D:\apps\nginx
nginx.exe -s quit
```

Nginx 最好配置停止脚本。没有停止脚本时，管理台只能强制结束记录到的监听进程，Nginx 主进程可能重新拉起工作进程。

## 配置文件

核心配置为本机文件 `project-mapping.json`，可从 [`project-mapping.example.json`](project-mapping.example.json) 复制生成。

`manager` 常用字段：

| 字段 | 说明 |
| --- | --- |
| `host` | 管理台监听地址，建议保持 `127.0.0.1` |
| `port` | 管理台端口，默认 `18600` |
| `frontendDir` | 前端静态文件目录 |
| `configRoot` | 托管项目配置目录 |
| `jarRoot` | 托管项目 JAR 目录 |
| `logRoot` | 管理台和项目日志目录 |
| `scriptRoot` | 旧版托管脚本目录，仅用于兼容已有项目 |
| `javaPath` | 管理台 Java 路径，留空时自动发现 |
| `minJavaVersion` | 管理台最低 Java 主版本 |

`projects` 常用字段：

| 字段 | 说明 |
| --- | --- |
| `projectKey` | 项目唯一标识，只建议使用字母、数字、点、下划线和连字符 |
| `displayName` | 页面显示名称 |
| `launchMode` | `standard-permission`、`standalone-jar` 或 `custom-script` |
| `configFile` | 标准权限项目使用的外部配置文件 |
| `jarFile` | 标准权限或独立 JAR 项目的运行文件 |
| `startScript` | 自定义项目的外部启动脚本 |
| `stopScript` | 自定义项目的可选外部停止脚本 |
| `serverPort` | 用于启动确认和运行监视的一个稳定监听端口 |
| `logDir` | 项目标准输出和错误日志目录 |
| `workDir` | 项目启动工作目录 |

建议优先通过管理台维护项目映射。手动编辑后应运行映射校验或冒烟测试。

## 常用命令

启动前环境自检：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\server\run-dashboard.ps1 -NoBrowser -SelfCheck
```

运行完整冒烟测试：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\smoke-test.ps1
```

校验项目映射：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\api-helper.ps1 -Action validate
```

列出可用项目：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\start-project.ps1 -ListProjects
```

启动或停止指定项目：

```bat
scripts\start-project.cmd <projectKey>
scripts\stop-project.cmd <projectKey>
```

## 目录结构

```text
permission-management-console/
├─ frontend/                    # 静态管理页面、样式和浏览器脚本
├─ server/                      # Java HTTP 桥接服务源码
├─ scripts/                     # PowerShell 项目管理脚本与测试
├─ 系统优化/                    # 设计记录和边界测试样本
├─ external-configs/            # 本机项目配置，不提交
├─ jars/                        # 本机项目 JAR，不提交
├─ logs/                        # 运行日志与 PID 状态，不提交
├─ project-scripts/             # 旧版托管脚本，不提交
├─ project-mapping.example.json # 可公开的配置模板
├─ project-mapping.json         # 本机真实映射，不提交
├─ LICENSE                      # MIT 开源许可证
└─ launch-manager.cmd           # Windows 启动入口
```

Java `.class` 文件不提交。启动脚本会在源码变化或缺少编译产物时自动调用 `javac`。

## 工作原理

```text
浏览器
  -> DashboardBridge 本地 HTTP 服务
  -> PowerShell API / 启停脚本
  -> project-mapping.json
  -> JAR、外部配置、日志和系统进程
```

运行状态使用项目标记、监视端口以及持久化的 PID 和进程启动时间共同识别，避免仅凭 JAR 文件名误判项目。

## 安全说明

- 保持 `manager.host` 为 `127.0.0.1`，除非已经增加额外访问控制。
- 自定义脚本会以当前 Windows 用户权限执行，只引用可信脚本。
- `application.properties` 可能包含数据库密码、密钥和内部地址，必须保留在 `external-configs/` 或其他 Git 忽略路径。
- JAR 可能包含内部业务代码且文件较大，不应提交到源码仓库。
- 日志可能包含请求参数、异常信息或敏感数据，不应提交。
- 提交前使用 `git status --short --ignored` 检查暂存范围。

## 故障排查

管理台无法启动时，先执行自检命令。常见原因包括：

- 没有创建 `project-mapping.json`。
- Java 版本低于 `manager.minJavaVersion`。
- 只有 JRE，没有可用的 `javac`，且 `.class` 尚未生成。
- 管理端口已被其他进程占用。
- 项目 JAR、配置文件或外部脚本路径不存在。
- 录入的监视端口与服务实际监听端口不一致。

项目启动失败时，查看对应 `logDir` 下最新的 `.out.log` 和 `.err.log` 文件。

## 开源许可

本项目基于 [MIT License](LICENSE) 开源，可以自由使用、复制、修改和分发，但需保留原始版权和许可声明。
