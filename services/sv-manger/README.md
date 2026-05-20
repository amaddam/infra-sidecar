# sv-manger

`sv-manger` 当前接入 LoongCollector，用于采集供应商价格 JSON 日志。

## Log Source

```text
/home/www/sv-manager/logs/providerSearchItineraryPrice.log
```

日志格式：

```text
json
```

## Kafka

```text
sv-manger.supplier-price.json
```

生产和测试使用同名 topic，通过不同 broker 区分环境。

## Config Files

```text
services/sv-manger/loongcollector/test/collector.yaml
services/sv-manger/loongcollector/prod/collector.yaml
```

业务侧只维护日志路径、文件名、格式、Kafka broker、topic 和压缩方式。安装、升级、回滚和状态检查逻辑在组件目录维护。
