# sv-manger

`sv-manger` 当前接入 LoongCollector，用于采集供应商价格 JSON 日志。

## Log Source

采集流：

```text
provider-search-itinerary-price
```

当前每条采集流对应一个 LoongCollector pipeline 文件。后续如果 `sv-manger` 需要采集其他业务类型日志，应新增采集流配置，而不是复用这个 pipeline 名称。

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

生产环境输出到 Kafka。

测试环境暂时没有 Kafka consumer，先输出到同目录文件：

```text
/home/www/sv-manager/logs/providerSearchItineraryPrice.loongcollector.out.log
```

## Config Files

```text
services/sv-manger/loongcollector/test/collector.yaml
services/sv-manger/loongcollector/prod/collector.yaml
```

业务侧只维护日志路径、文件名、格式、Kafka broker、topic 和压缩方式。安装、升级、回滚和状态检查逻辑在组件目录维护。
