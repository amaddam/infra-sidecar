# infra-sidecar

`infra-sidecar` 是主机侧基础组件部署仓库。它把“哪些服务需要哪些 sidecar 组件、发布到哪些机器、用什么 Jenkins 流程执行”放进 Git 管理。

本仓库当前只接入 `loongcollector`，但目录和 Jenkins 流程按多服务、多组件扩展设计。

## Architecture

仓库分为四层：

```mermaid
flowchart TB
  Jenkins["Jenkins Job"]
  ComponentJenkins["components/<component>/Jenkinsfile"]
  ComponentCI["components/<component>/ci/<env>.properties"]
  CommonCI["common/ci/component_pipeline.groovy"]
  Common["common/ shared shell libraries"]
  Components["components/<component>/ platform implementation"]
  Inventories["inventories/<env>/<service>.txt target hosts"]
  Services["services/<service>/<component>/<env>/ business config"]
  Hosts["ECS hosts"]
  Downstream["Kafka / Flink / OSS / DataWorks / SelectDB"]

  Jenkins --> ComponentJenkins
  ComponentJenkins --> CommonCI
  ComponentJenkins --> ComponentCI
  CommonCI --> Common
  CommonCI --> Components
  CommonCI --> Inventories
  CommonCI --> Services
  Components --> Hosts
  Services --> Hosts
  Hosts --> Downstream
```

职责边界：

- `components/<component>/Jenkinsfile`：组件自己的 Jenkins 入口。
- `components/<component>/ci/`：组件环境级默认参数，例如机器列表、版本、批次大小。
- `common/ci/`：跨组件复用的 Jenkins 流水线。
- `common/`：跨组件复用的 shell 工具，例如 SSH、inventory 校验、日志输出。
- `components/`：组件平台实现，例如安装、升级、状态检查、回滚。
- `inventories/`：发布目标机器清单，只允许发布到清单内机器。
- `services/`：业务服务声明的组件配置，例如日志路径、Kafka topic、broker。

本仓库不负责创建 Kafka Topic，不管理 Flink、OSS、DataWorks、SelectDB 的任务和表结构。

## Data Boundary

整体日志链路如下：

```mermaid
flowchart LR
  App["Java Application"]
  Log["Local JSON log file"]
  Sidecar["LoongCollector on ECS"]
  Kafka["Alibaba Cloud Kafka"]
  Flink["Alibaba Cloud Flink"]
  OSS["OSS JSONL"]
  DataWorks["DataWorks Scheduler"]
  SelectDB["SelectDB ODS"]

  App --> Log
  Log --> Sidecar
  Sidecar --> Kafka
  Kafka --> Flink
  Flink --> OSS
  OSS --> DataWorks
  DataWorks --> SelectDB
```

`infra-sidecar` 的控制范围只到：

```text
ECS host -> sidecar install/upgrade/config/status/rollback
```

Kafka 之后的消费链路由对应数据平台流程负责。

## Full Directory Structure

```text
infra-sidecar/
  README.md                              # 仓库级架构、目录规范、扩展方法
  .gitattributes                         # 固定脚本和配置文件换行格式
  .gitignore                             # 忽略构建产物、运行时缓存和 IDE 文件

  common/                                # 跨组件公共能力；不放组件、服务、环境专属逻辑
    ci/                                  # 公共 Jenkins 流水线
      component_pipeline.groovy          # 组件 Jenkinsfile 负责加载的通用 pipeline
    bin/                                 # 公共命令入口
      componentctl.sh                    # 把 component/action 分发给具体组件脚本
    lib/                                 # 公共 shell 函数库
      inventory.sh                       # inventory 读取和目标机器校验
      log.sh                             # 日志输出函数
      ssh.sh                             # SSH/SCP 封装

  components/                            # 平台侧组件实现；每个组件一个目录
    loongcollector/
      Jenkinsfile                        # Jenkins Job 的 Script Path 指向这里
      README.md                          # 组件级说明：安装、升级、配置、回滚、验证点
      component.yaml                     # 组件元数据：服务名、安装器、远程路径、状态命令等
      versions.yaml                      # 组件版本目标状态
      ci/                                # 组件在不同环境的 Jenkins 默认参数
        test.properties                  # 测试环境发布参数
        prod.properties                  # 生产环境发布参数
      defaults/                          # 组件默认配置模板
        ilogtail_config.json             # LoongCollector 默认运行参数
      scripts/                           # 组件动作脚本；由 common/bin/componentctl.sh 调用
        deploy.sh                        # 部署入口：安装/升级/下发配置
        render_config.sh                 # 业务配置渲染为组件配置
        remote_apply.sh                  # 目标机器上执行的安装/配置/回滚脚本
        rollback.sh                      # 手动回滚入口
        status.sh                        # 状态检查入口

    <another-component>/                 # 未来新增组件示例，不是当前已实现目录
      Jenkinsfile                        # 新组件 Jenkins 入口
      README.md                          # 新组件说明
      component.yaml                     # 新组件元数据
      versions.yaml                      # 新组件版本目标状态
      ci/                                # 新组件环境参数
        test.properties
        prod.properties
      defaults/                          # 新组件默认配置模板
      scripts/                           # 新组件动作脚本

  inventories/                           # 发布目标机器清单；按环境/服务拆分
    test/
      sv-manger.txt                      # 测试环境 sv-manger 目标机器
    prod/
      sv-manger.txt                      # 生产环境 sv-manger 目标机器

  services/                              # 业务侧配置；按服务/组件/环境拆分
    sv-manger/
      README.md                          # 服务级说明：接入哪些 sidecar、业务配置归属
      loongcollector/
        test/
          collector.yaml                 # 测试环境 LoongCollector 业务配置
        prod/
          collector.yaml                 # 生产环境 LoongCollector 业务配置

    <another-service>/                   # 未来新增服务示例，不是当前已实现目录
      README.md                          # 新服务说明
      <component>/
        test/
          <config files>                 # 新服务测试环境组件配置
        prod/
          <config files>                 # 新服务生产环境组件配置
```

这个目录树是本仓库的主约定。后面新增组件、服务、环境时，优先按这个结构扩展，而不是在现有组件目录里混放别的职责。

## Directory Rules

### `common/`

跨组件复用层。这里的文件不能依赖某个具体组件、具体服务或具体环境。

```text
common/
  ci/
    component_pipeline.groovy
  bin/
    componentctl.sh
  lib/
    inventory.sh
    log.sh
    ssh.sh
```

放什么：

- 多组件共用的 Jenkins 流水线编排。
- 多组件共用的命令入口。
- 多组件共用的 shell 函数库。
- 通用校验脚本，例如后续的 `validate_tree.sh`、`shellcheck.sh`。

不放什么：

- 不放 LoongCollector、ossutil 等组件专属安装逻辑。
- 不放 `sv-manger` 这类服务配置。
- 不放 Kafka broker、topic、日志路径。
- 不放环境机器清单。

### `components/`

平台侧组件实现。每个组件一个目录，组件自己拥有 Jenkins 入口、版本、默认参数、脚本和组件说明。

```text
components/
  <component>/
    Jenkinsfile
    README.md
    component.yaml
    versions.yaml
    ci/
      test.properties
      prod.properties
    defaults/
    scripts/
```

放什么：

- `Jenkinsfile`：该组件的 Jenkins 入口。
- `ci/*.properties`：该组件在不同环境的默认发布参数，例如版本、region、批次大小。
- `component.yaml`：组件级元数据，例如服务名、安装路径、远程目录。
- `versions.yaml`：组件版本目标状态。
- `defaults/`：组件默认配置模板。
- `scripts/`：组件动作脚本，例如 `deploy.sh`、`status.sh`、`rollback.sh`。

不放什么：

- 不放某个业务服务的日志路径或 Kafka topic。
- 不放某个环境的机器 IP 清单。
- 不放跨组件公共库。

### `inventories/`

发布目标机器清单。机器清单按环境和服务拆分。

```text
inventories/
  test/
    <service>.txt
  prod/
    <service>.txt
```

格式：

```text
# host [user] [port]
172.16.0.52
172.16.0.154 www 4331
```

放什么：

- 允许 Jenkins 发布到的目标机器 IP。
- 必要时可以在单行覆盖 SSH 用户和端口。

不放什么：

- 不放 Kafka、日志路径、组件版本。
- 不放未纳管机器。脚本会拒绝发布到 inventory 外的 IP。

### `services/`

业务侧配置。每个服务一个目录，服务下按组件和环境拆分。

```text
services/
  <service>/
    README.md
    <component>/
      test/
        collector.yaml
      prod/
        collector.yaml
```

放什么：

- 业务拥有的配置，例如日志路径、日志文件名、日志格式。
- 下游目标，例如 Kafka broker、topic、压缩方式。
- 服务 README，说明这个服务接入了哪些 sidecar 组件。

不放什么：

- 不放组件安装脚本。
- 不放 Jenkins pipeline。
- 不放机器清单。

### Root Files

- `.gitattributes`：固定 shell、Jenkinsfile、Groovy、YAML 的 LF 换行。
- `.gitignore`：忽略构建产物和运行时缓存；显式允许 `common/bin/` 入库。
- `README.md`：仓库级架构、目录规范、扩展方法。

## How To Extend

### 新增组件

例如新增 `ossutil`：

```text
components/ossutil/
  Jenkinsfile
  README.md
  component.yaml
  versions.yaml
  ci/
    test.properties
    prod.properties
  defaults/
  scripts/
    deploy.sh
    status.sh
    rollback.sh
```

要求：

- Jenkins 入口放 `components/ossutil/Jenkinsfile`。
- 组件动作由 `common/bin/componentctl.sh ossutil <action>` 分发到 `components/ossutil/scripts/<action>.sh`。
- 如果能复用公共 Jenkins 流水线，就在组件 Jenkinsfile 中加载 `common/ci/component_pipeline.groovy`。
- 组件专属变量、路径、命令只放组件目录，不进入 `common/`。

### 新增服务

例如新增 `provider-search`：

```text
inventories/
  test/provider-search.txt
  prod/provider-search.txt

services/
  provider-search/
    README.md
    loongcollector/
      test/collector.yaml
      prod/collector.yaml
```

要求：

- 机器 IP 写入 `inventories/<env>/<service>.txt`。
- 业务配置写入 `services/<service>/<component>/<env>/`。
- 不修改组件脚本，除非组件本身能力不足。

### 新增环境

例如新增 `staging`：

```text
components/loongcollector/ci/staging.properties
inventories/staging/sv-manger.txt
services/sv-manger/loongcollector/staging/collector.yaml
```

同时需要让公共 Jenkins 参数 `ENV` 包含 `staging`。如果环境列表变多，后续应把环境列表从代码挪到仓库配置文件。

### 修改发布目标

只改：

```text
inventories/<env>/<service>.txt
```

不要在 Jenkinsfile 或组件脚本里写死机器 IP。

### 修改业务采集配置

只改：

```text
services/<service>/<component>/<env>/
```

不要在组件脚本里写死业务日志路径、topic 或 broker。

## Release Flow

Jenkins 发布流程：

```mermaid
flowchart TD
  Start["Start Jenkins build"]
  Params["Read Jenkins parameters"]
  Hosts["Resolve target hosts from inventory"]
  Plan["Print release plan and batches"]
  Confirm{"prod deploy/rollback?"}
  Manual["Manual confirmation"]
  Render["Render component config"]
  DryRun{"DRY_RUN?"}
  Batch["Run selected action by batch"]
  Remote["SSH/SCP to target hosts"]
  Apply["Component script applies action"]
  Status["Check process status"]
  Done["Finish"]

  Start --> Params --> Hosts --> Plan --> Confirm
  Confirm -- yes --> Manual --> Render
  Confirm -- no --> Render
  Render --> DryRun
  DryRun -- true --> Done
  DryRun -- false --> Batch --> Remote --> Apply --> Status --> Done
```

生产环境规则：

- 多台机器通过 checkbox 选择，默认不选择任何机器。
- 可选择 `all` 发布 inventory 内全部机器。
- `all` 不能和单个 IP 混选。
- 目标 IP 必须存在于 `inventories/<env>/<service>.txt`。
- `deploy` 和 `rollback` 需要人工确认。
- `status` 不需要人工确认。

## Current Services

| Service | Component | Test hosts | Prod hosts |
| --- | --- | ---: | ---: |
| `sv-manger` | `loongcollector` | 1 | 16 |

服务配置见 [services/sv-manger/README.md](C:/Java/project/SkyTour/infra-sidecar/services/sv-manger/README.md)。

组件实现见 [components/loongcollector/README.md](C:/Java/project/SkyTour/infra-sidecar/components/loongcollector/README.md)。

## Operations

Jenkins 参数：

| Parameter | Purpose |
| --- | --- |
| `ENV` | `test` or `prod` |
| `ACTION` | `deploy`, `status`, `rollback` |
| `APPLY_MODE` | `reload` or `restart` |
| `ROLLBACK_BUILD_ID` | `rollback` 时使用，默认 `latest` |
| `DRY_RUN` | 只输出计划和渲染配置，不执行 SSH/SCP |
| `DEPLOY_HOSTS` | 生产多机环境使用，支持 `all` 或指定 IP |

环境默认值在：

```text
components/<component>/ci/test.properties
components/<component>/ci/prod.properties
```

Jenkins Job 配置：

```text
Definition: Pipeline script from SCM
Script Path: components/loongcollector/Jenkinsfile
```

如果从 `test` 切换到 `prod`，第一次运行会刷新 `DEPLOY_HOSTS` checkbox 选项；刷新后再选择生产机器执行发布。

## Safety Rules

- Git 中不保存 SSH 密码、Kafka 密码、AK/SK。
- Jenkins 通过 `www` 用户、`4331` 端口访问目标机器。
- `www` 用户需要免密 sudo。
- 生产目标机器必须由 Jenkins 参数选择，默认空。
- 发布脚本会在目标机器保存部署前备份，用于 `rollback`。
- `.sh`、`Jenkinsfile`、`.groovy`、`.yaml` 固定为 LF 换行。
