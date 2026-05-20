# LoongCollector

本组件负责在 ECS 主机上安装、升级、配置和检查 LoongCollector。

## Scope

当前组件默认值：

```text
region: cn-shanghai
version: 3.3.2
ssh user: www
ssh port: 4331
apply mode: reload
```

组件不创建 Kafka Topic，不校验 Kafka 是否成功写入，也不校验下游 Flink 是否消费。

## Component Flow

```mermaid
flowchart TD
  Jenkins["Jenkins pipeline"]
  Render["render_config.sh"]
  Deploy["deploy.sh"]
  SSH["SSH/SCP to ECS"]
  Remote["remote_apply.sh"]
  Detect{"Installed?"}
  Install["install -v target_version"]
  Version{"Same version?"}
  Upgrade["upgrade -v target_version"]
  Config["Backup and copy config"]
  ApplyMode{"APPLY_MODE"}
  Reload["reload mode: status only"]
  Restart["restart service"]
  Status["loongcollectord status"]
  Rollback["rollback on failure"]

  Jenkins --> Render --> Deploy --> SSH --> Remote --> Detect
  Detect -- no --> Install --> Config
  Detect -- yes --> Version
  Version -- yes --> Config
  Version -- no --> Upgrade --> Config
  Config --> ApplyMode
  ApplyMode -- reload --> Reload --> Status
  ApplyMode -- restart --> Restart --> Status
  Status -- fail --> Rollback
```

## Deploy Behavior

`deploy` 的二进制处理规则：

```text
未安装:
  install -v 3.3.2

已安装且版本不同:
  upgrade -v 3.3.2

已安装且版本相同:
  跳过二进制变更，只下发配置
```

使用 `upgrade` 而不是用 `install` 覆盖已有安装，是为了尽量保留 LoongCollector 的配置和 checkpoint。

## Apply Mode

`reload`：

- 下发配置
- 不主动重启
- 只执行 `sudo /etc/init.d/loongcollectord status`
- status 失败时执行 rollback

`restart`：

- 下发配置
- 执行 `sudo /etc/init.d/loongcollectord restart`
- 再执行 status
- restart/status 失败时执行 rollback

注意：`reload` 当前只代表“不重启并检查进程存活”，不保证 LoongCollector 已经动态加载新配置。

## Rollback

部署前会备份：

```text
/home/www/loongcollector-deploy/backups/<build-id>/
  pipeline.yaml
  ilogtail_config.json
  app_info.json
  deploy_state.env
```

回滚规则：

```text
本次只改配置:
  恢复配置备份

本次执行过 upgrade:
  尝试 upgrade 回部署前版本
  恢复配置备份

本次从未安装变成已安装:
  尝试 uninstall/stop
  恢复到部署前未安装状态
```

降级能力依赖 LoongCollector 官方 installer 的实际行为，需要先在测试环境验证。

## Files

```text
components/loongcollector/
  Jenkinsfile                  # 组件 Jenkins 入口
  component.yaml              # 路径、服务名、安装器 URL 模板
  versions.yaml               # 环境默认版本
  ci/
    prod.properties            # 生产 Jenkins 默认参数
    test.properties            # 测试 Jenkins 默认参数
  defaults/
    ilogtail_config.json      # 默认运行参数
  scripts/
    render_config.sh          # 业务 YAML -> LoongCollector pipeline YAML
    deploy.sh                 # Jenkins 侧入口
    status.sh                 # 批量状态检查
    rollback.sh               # 手动回滚入口
    remote_apply.sh           # 目标机器执行脚本
```

## Known Verification Points

测试环境需要先确认：

- `/usr/local/ilogtail/user_yaml_config.d` 是否是 3.3.2 本地 pipeline 配置的正确目录。
- 渲染出的 `flusher_kafka_v2` 配置是否匹配当前 LoongCollector 版本。
- `reload` 模式是否能被 LoongCollector 自动加载。
- `upgrade -v <old_version>` 是否支持降级。
