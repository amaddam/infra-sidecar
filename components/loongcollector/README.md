# LoongCollector

本组件负责在 ECS 主机上安装、升级、配置和检查 LoongCollector。

## Scope

当前组件默认值：

```text
region: cn-shanghai
version: 3.3.2
ssh user: www
ssh port: 4331
install home: /home/www/loongcollector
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
  Install["extract package to /home/www"]
  Version{"Same version?"}
  Upgrade["switch current symlink"]
  Config["Backup and copy config"]
  ApplyMode{"APPLY_MODE"}
  Reload["reload mode: status only"]
  Restart["restart service"]
  Status["systemctl status loongcollector-www"]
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

## Pipeline Naming

LoongCollector 本地配置文件名来自业务配置：

```yaml
pipeline:
  name: provider-search-itinerary-price
```

目标机器上的配置文件会写入：

```text
/home/www/loongcollector/conf/continuous_pipeline_config/local/<pipeline.name>.yaml
```

一个业务服务可以有多条采集流。原则上“一种采集流一个 pipeline 文件”，不要把业务语义写死在组件脚本里。

## Deploy Behavior

`deploy` 的二进制处理规则：

```text
未安装:
  解压 loongcollector-3.3.2.linux-amd64.tar.gz 到 /home/www/loongcollector/releases/loongcollector-3.3.2
  current 软链指向该 release
  创建/更新 systemd unit: loongcollector-www

已安装且版本不同:
  解压新版本 release
  current 软链切到新版本

已安装且版本相同:
  跳过二进制变更，只下发配置
```

LoongCollector 主体文件都在 `/home/www/loongcollector` 下，系统目录只放一个 systemd unit：

```text
/etc/systemd/system/loongcollector-www.service
```

如果机器上曾经通过阿里云 SLS installer 安装过 `/etc/init.d/loongcollectord`，新部署会先 stop 旧服务，避免两个 LoongCollector 同时运行。

## Apply Mode

`reload`：

- 下发配置
- 不主动重启
- 如果服务未运行，则启动 `loongcollector-www`
- 如果服务已运行，只执行 `sudo systemctl status loongcollector-www`
- status 失败时执行 rollback

`restart`：

- 下发配置
- 执行 `sudo systemctl restart loongcollector-www`
- 再执行 status
- restart/status 失败时执行 rollback

注意：`reload` 当前只代表“不重启并检查进程存活”，不保证 LoongCollector 已经动态加载新配置。

## Rollback

部署前会备份：

```text
/home/www/loongcollector-deploy/backups/<build-id>/
  pipeline.yaml
  instance_config.tar.gz
  deploy_state.env
```

回滚规则：

```text
本次只改配置:
  恢复配置备份

本次执行过 upgrade:
  current 软链切回部署前 release
  恢复配置备份

本次从未安装变成已安装:
  stop/disable loongcollector-www
  恢复到部署前未安装状态
```

回滚不依赖阿里云 installer，版本切换通过 `/home/www/loongcollector/current` 软链完成。

## Files

```text
components/loongcollector/
  Jenkinsfile                  # 组件 Jenkins 入口
  component.yaml              # 路径、服务名、安装包 URL 模板
  versions.yaml               # 环境默认版本
  ci/
    prod.properties            # 生产 Jenkins 默认参数
    test.properties            # 测试 Jenkins 默认参数
  defaults/
    ilogtail_config.json      # 默认运行参数样例，deploy 默认不覆盖目标机启动配置
  scripts/
    render_config.sh          # 业务 YAML -> LoongCollector pipeline YAML
    deploy.sh                 # Jenkins 侧入口
    status.sh                 # 批量状态检查
    rollback.sh               # 手动回滚入口
    remote_apply.sh           # 目标机器执行脚本
```

## Known Verification Points

测试环境需要先确认：

- `/home/www/loongcollector/conf/continuous_pipeline_config/local` 是否能按文档热加载本地 pipeline。
- 渲染出的 `flusher_kafka_v2` 配置是否匹配当前 LoongCollector 版本。
- `reload` 模式是否能被 LoongCollector 自动加载。
- systemd unit `loongcollector-www` 是否符合测试机器启动策略。
