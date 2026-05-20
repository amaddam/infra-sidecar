def runPipeline(Map pipelineConfig) {
    def componentName = pipelineConfig.componentName
    if (!componentName) {
        error('componentName is required')
    }
    def componentConfigDir = pipelineConfig.componentConfigDir ?: "components/${componentName}/ci"
    def selectedEnvironment = params.ENV ?: 'test'
    def envConfig

    node {
        checkout scm
        envConfig = loadEnvConfig("${componentConfigDir}/${selectedEnvironment}.properties")
    }

    def fixedEnvironment = envConfig.fixedEnvironment
    def allServers = splitCsv(envConfig.allServers as String)
    def serviceName = envConfig.serviceName
    if (!serviceName) {
        error("serviceName is required in ${componentConfigDir}/${selectedEnvironment}.properties")
    }
    def version = envConfig.componentVersion ?: envConfig.version
    if (!version) {
        error("componentVersion is required in ${componentConfigDir}/${selectedEnvironment}.properties")
    }
    def region = envConfig.componentRegion ?: envConfig.region ?: ''
    def deployUser = envConfig.deployUser ?: 'www'
    def deployPort = envConfig.deployPort ?: '4331'
    def batchSize = (envConfig.batchSize ?: '1') as Integer
    def batchPauseSeconds = (envConfig.batchPauseSeconds ?: '0') as Integer
    def defaultApplyMode = envConfig.defaultApplyMode ?: 'reload'

    def parameterDefinitions = [
        choice(name: 'ENV', choices: envChoices(selectedEnvironment), description: '目标环境。切换环境后先运行一次用于刷新 DEPLOY_HOSTS 选项。'),
        choice(name: 'ACTION', choices: ['deploy', 'status', 'rollback'], description: 'deploy: install/upgrade/configure; status: check process; rollback: restore backup'),
        choice(name: 'APPLY_MODE', choices: applyModeChoices(defaultApplyMode), description: 'reload does not restart; restart lets the component restart its service'),
        string(name: 'ROLLBACK_BUILD_ID', defaultValue: 'latest', description: 'Only used when ACTION=rollback. Use latest or a Jenkins build number.'),
        booleanParam(name: 'DRY_RUN', defaultValue: false, description: 'Only print target plan and rendered config, do not SSH/SCP/change hosts')
    ]

    if (allServers.size() > 1) {
        parameterDefinitions << extendedChoice(
            name: 'DEPLOY_HOSTS',
            type: 'PT_CHECKBOX',
            description: "选择要发布的 ${serviceName} ${fixedEnvironment} 节点。可选 all 或一个/多个 IP，all 不能和 IP 混选。",
            multiSelectDelimiter: ',',
            value: (['all'] + allServers).join(','),
            defaultValue: '',
            quoteValue: false,
            visibleItemCount: 12
        )
    }

    properties([
        disableConcurrentBuilds(),
        buildDiscarder(logRotator(numToKeepStr: '10')),
        parameters(parameterDefinitions)
    ])

    timestamps {
        node {
            def selectedHosts = parseDeployHosts(allServers)
            def batches = chunkList(selectedHosts, batchSize)

            stage('Plan') {
                echo """Plan:
Environment: ${fixedEnvironment}
Service: ${serviceName}
Component: ${componentName}
Action: ${params.ACTION}
Version: ${version}
Region: ${region}
Apply mode: ${params.APPLY_MODE}
Dry run: ${params.DRY_RUN}
Rollback build: ${params.ROLLBACK_BUILD_ID}
SSH: ${deployUser}@<host>:${deployPort}
Targets (${selectedHosts.size()}): ${selectedHosts.join(',')}
Batch size: ${batchSize}
Batch pause seconds: ${batchPauseSeconds}
"""
                batches.eachWithIndex { batch, index ->
                    echo "Batch ${index + 1}: ${batch.join(',')}"
                }
            }

            if (fixedEnvironment == 'prod' && params.ACTION != 'status' && !params.DRY_RUN) {
                stage('Production Confirm') {
                    input message: """确认执行生产 ${componentName} ${params.ACTION}?

服务: ${serviceName}
组件: ${componentName}
版本: ${version}
回滚构建: ${params.ROLLBACK_BUILD_ID}
目标机器数: ${selectedHosts.size()}
目标机器: ${selectedHosts.join(', ')}
每批台数: ${batchSize}
批次间隔: ${batchPauseSeconds}s
应用模式: ${params.APPLY_MODE}
""", ok: '确认发布'
                }
            }

            if (params.ACTION == 'deploy' || params.DRY_RUN) {
                stage('Render Config') {
                    sh """
                        bash common/bin/componentctl.sh '${componentName}' render_config \
                          --env '${fixedEnvironment}' \
                          --service '${serviceName}' \
                          --output '.work/rendered-${fixedEnvironment}-${serviceName}.yaml'
                    """
                }
            }

            if (params.DRY_RUN) {
                echo 'DRY_RUN=true, stop before remote execution.'
                return
            }

            if (params.ACTION == 'status') {
                stage('Status') {
                    runComponentAction(componentName, 'status', fixedEnvironment, serviceName, selectedHosts, deployUser, deployPort, version, region, params.APPLY_MODE, env.BUILD_NUMBER)
                }
                return
            }

            batches.eachWithIndex { batch, index ->
                stage("${params.ACTION.capitalize()} Batch ${index + 1}") {
                    def actionBuildId = params.ACTION == 'rollback' ? params.ROLLBACK_BUILD_ID : env.BUILD_NUMBER
                    runComponentAction(componentName, params.ACTION, fixedEnvironment, serviceName, batch, deployUser, deployPort, version, region, params.APPLY_MODE, actionBuildId)
                }
                if (batchPauseSeconds > 0 && index < batches.size() - 1) {
                    sleep time: batchPauseSeconds, unit: 'SECONDS'
                }
            }
        }
    }
}

def runComponentAction(String componentName, String action, String envName, String serviceName, List hosts, String deployUser, String deployPort, String version, String region, String applyMode, String buildNumber) {
    withEnv([
        "SSH_USER=${deployUser}",
        "SSH_PORT=${deployPort}",
        "COMPONENT_VERSION=${version}",
        "COMPONENT_REGION=${region}",
        "APPLY_MODE=${applyMode}",
        "BUILD_ID=${buildNumber ?: 'manual'}",
        "DRY_RUN=false"
    ]) {
        sh """
            bash common/bin/componentctl.sh '${componentName}' '${action}' \
              --env '${envName}' \
              --service '${serviceName}' \
              --hosts '${hosts.join(',')}'
        """
    }
}

def splitCsv(String value) {
    if (value == null || value.trim().isEmpty()) {
        return []
    }
    return value.split(',').collect { it.trim() }.findAll { it }
}

def loadEnvConfig(String path) {
    def content = readFile(file: path)
    def envConfig = [:]
    content.readLines().each { line ->
        def trimmed = line?.trim()
        if (!trimmed || trimmed.startsWith('#')) {
            return
        }
        int separatorIndex = trimmed.indexOf('=')
        if (separatorIndex <= 0) {
            return
        }
        def key = trimmed.substring(0, separatorIndex).trim()
        def value = trimmed.substring(separatorIndex + 1).trim()
        envConfig[key] = value
    }
    return envConfig
}

def envChoices(String selectedEnvironment) {
    def envs = ['test', 'prod']
    if (selectedEnvironment == 'prod') {
        return ['prod', 'test']
    }
    return envs
}

def parseDeployHosts(List allServers) {
    if (allServers.size() == 1) {
        return allServers
    }

    def selectedHosts = splitCsv(params.DEPLOY_HOSTS)
    if (selectedHosts.isEmpty()) {
        error('请至少选择一个发布节点，或选择 all。')
    }

    if ('all' in selectedHosts) {
        if (selectedHosts.size() > 1) {
            error('all 不能和单个 IP 同时选择。')
        }
        return allServers
    }

    def invalidHosts = selectedHosts.findAll { !(it in allServers) }
    if (!invalidHosts.isEmpty()) {
        error("不允许发布到这些节点: ${invalidHosts.join(', ')}")
    }
    return selectedHosts
}

def chunkList(List values, Integer size) {
    if (size == null || size <= 0) {
        size = 1
    }
    def result = []
    for (int i = 0; i < values.size(); i += size) {
        result << new ArrayList(values.subList(i, Math.min(i + size, values.size())))
    }
    return result
}

def applyModeChoices(String defaultApplyMode) {
    def modes = ['reload', 'restart']
    if (defaultApplyMode == 'restart') {
        return ['restart', 'reload']
    }
    return modes
}

return this
