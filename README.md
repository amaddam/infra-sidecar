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

## Directory Layout

```text
infra-sidecar/
  README.md
  .gitattributes
  .gitignore

  common/
    ci/
      component_pipeline.groovy
    bin/
      componentctl.sh
    lib/
      inventory.sh
      log.sh
      ssh.sh

  components/
    loongcollector/
      Jenkinsfile
      README.md
      component.yaml
      versions.yaml
      ci/
        prod.properties
        test.properties
      defaults/
      scripts/

  inventories/
    prod/
      sv-manger.txt
    test/
      sv-manger.txt

  services/
    sv-manger/
      README.md
      loongcollector/
        prod/
          collector.yaml
        test/
          collector.yaml
```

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
