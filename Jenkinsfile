pipeline {
    agent any

    options {
        skipDefaultCheckout(true)
        timeout(time: 60, unit: 'MINUTES')
    }

    triggers {
        gitlab(
            triggerOnPush: true,
            triggerOnMergeRequest: true,
            branchFilterType: 'All'
        )
    }

    environment {
        ECR_REGISTRY    = credentials('ecr-registry-url')
        IMAGE_NAME      = 'ted-search-project'
        PROXY_IMAGE_NAME = 'ted-search-proxy'
        AWS_REGION      = 'ap-south-1'
        COMPOSE_PROJECT  = "ted-ci-${BUILD_NUMBER}"
        CONTAINER_SUFFIX = "${BUILD_NUMBER}"
        HOST_PORT        = "${10000 + BUILD_NUMBER.toInteger()}"
        FAILED_STAGE     = ''
        JAVA_HOME       = '/opt/java/jdk8'
        TF_VAR_git_deploy_token = credentials('git_deploy_token')
        TF_VAR_git_deploy_value = credentials('git_deploy_value')
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    env.GIT_SHA        = sh(returnStdout: true, script: 'git rev-parse --short HEAD').trim()
                    env.BRANCH_SLUG    = env.BRANCH_NAME.replaceAll('[^a-zA-Z0-9]', '-').toLowerCase()
                    env.GIT_COMMIT_MSG = sh(returnStdout: true, script: 'git log -1 --format=%B').trim()

                    env.FEATURE_NAME = env.BRANCH_NAME.startsWith('feature/') ?
                        env.BRANCH_NAME.replaceFirst('feature/', '').replaceAll('[^a-zA-Z0-9]', '-').toLowerCase() : ''

                    env.DEPLOY_TEST_ENV = (env.BRANCH_NAME == 'main' || (env.FEATURE_NAME && env.GIT_COMMIT_MSG.contains('#test'))) ? 'true' : 'false'
                }
            }
            post {
                failure { script { env.FAILED_STAGE = 'Checkout' } }
            }
        }

        stage('Build + Unit Tests') {
            steps {
                sh 'cd app && ./mvnw verify -Dmaven.repo.local=/var/jenkins_home/.m2/repository'
            }
            post {
                failure { script { env.FAILED_STAGE = 'Build + Unit Tests' } }
            }
        }

        stage('Build Docker Image') {
            steps {
                sh "docker build --target ted-app   -t ${env.IMAGE_NAME}:build-${env.BUILD_NUMBER} ."
                sh "docker build --target ted-proxy -t ${env.PROXY_IMAGE_NAME}:proxy-${env.BUILD_NUMBER} ."
            }
            post {
                failure { script { env.FAILED_STAGE = 'Build Docker Image' } }
            }
        }

        stage('Integration Test') {
            steps {
                sh "ECR_REPO=${env.IMAGE_NAME} PROXY_REPO=${env.PROXY_IMAGE_NAME} APP_TAG=build-${env.BUILD_NUMBER} PROXY_TAG=proxy-${env.BUILD_NUMBER} HOST_PORT=${env.HOST_PORT} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} up -d"
                sh '''
                    echo "Waiting for stack to become healthy..."
                    CONTAINER_NAME="ted-app-${CONTAINER_SUFFIX}"
                    MAX=12
                    for i in $(seq 1 $MAX); do
                        STATUS=$(docker inspect --format="{{.State.Health.Status}}" $CONTAINER_NAME 2>/dev/null || echo "not_found")
                        if [ "$STATUS" = "healthy" ]; then
                            echo "Stack healthy after ${i} attempts"
                            break
                        fi
                        if [ $i -eq $MAX ]; then
                            echo "ERROR: Stack not healthy after $(( MAX * 10 ))s - last status: $STATUS"
                            exit 1
                        fi
                        echo "Attempt ${i}/${MAX} - status: $STATUS - retrying in 10s..."
                        sleep 10
                    done
                '''
                script {
                    docker.image('python:3-slim').inside("--network ${env.COMPOSE_PROJECT}_ted-network -e HOME=/tmp") {
                        sh '''
                            pip install --user requests -q
                            TARGET_URL=http://nginx:80 bash tests/run-tests.sh
                        '''
                    }
                }
            }
            post {
                always {
                    sh "ECR_REPO=${env.IMAGE_NAME} PROXY_REPO=${env.PROXY_IMAGE_NAME} APP_TAG=build-${env.BUILD_NUMBER} PROXY_TAG=proxy-${env.BUILD_NUMBER} HOST_PORT=${env.HOST_PORT} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} logs --no-color > tests/integration-test.log 2>&1 || true"
                    sh "ECR_REPO=${env.IMAGE_NAME} PROXY_REPO=${env.PROXY_IMAGE_NAME} APP_TAG=build-${env.BUILD_NUMBER} PROXY_TAG=proxy-${env.BUILD_NUMBER} HOST_PORT=${env.HOST_PORT} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} down -v || true"
                }
                failure { script { env.FAILED_STAGE = 'Integration Test' } }
            }
        }

        stage('Push to ECR') {
            steps {
                script {
                    sh """
                        aws ecr get-login-password --region ${env.AWS_REGION} | \
                            docker login --username AWS --password-stdin ${env.ECR_REGISTRY}
                    """

                    def appTags
                    if (env.BRANCH_NAME == 'main') {
                        appTags = ['latest', 'main-latest', "main-${env.BUILD_NUMBER}", env.GIT_SHA]
                    } else if (env.FEATURE_NAME) {
                        appTags = ["feature-${env.FEATURE_NAME}", "${env.BRANCH_SLUG}-${env.BUILD_NUMBER}", env.GIT_SHA]
                    } else {
                        appTags = ["${env.BRANCH_SLUG}-${env.BUILD_NUMBER}", env.GIT_SHA]
                    }

                    (appTags + ["app-${env.BUILD_NUMBER}"]).each { tag ->
                        sh "docker tag ${env.IMAGE_NAME}:build-${env.BUILD_NUMBER} ${env.ECR_REGISTRY}/${env.IMAGE_NAME}:${tag}"
                    }

                    sh "docker tag ${env.PROXY_IMAGE_NAME}:proxy-${env.BUILD_NUMBER} ${env.ECR_REGISTRY}/${env.PROXY_IMAGE_NAME}:proxy-${env.BUILD_NUMBER}"

                    sh "docker push --all-tags ${env.ECR_REGISTRY}/${env.IMAGE_NAME}"
                    sh "docker push --all-tags ${env.ECR_REGISTRY}/${env.PROXY_IMAGE_NAME}"

                    (appTags + ["app-${env.BUILD_NUMBER}"]).each { tag ->
                        sh "docker rmi ${env.ECR_REGISTRY}/${env.IMAGE_NAME}:${tag} || true"
                    }
                    sh "docker rmi ${env.ECR_REGISTRY}/${env.PROXY_IMAGE_NAME}:proxy-${env.BUILD_NUMBER} || true"
                }
            }
            post {
                failure { script { env.FAILED_STAGE = 'Push to ECR' } }
            }
        }

        stage('Provision Test Environment') {
            when {
                expression { env.DEPLOY_TEST_ENV == 'true' }
            }
            options {
                timeout(time: 30, unit: 'MINUTES')
            }
            steps {
                script {
                    def buildSuffix = "test-${env.BUILD_NUMBER}"
                    def stateKey    = "terraform/ci/ted-search-${env.BUILD_NUMBER}/terraform.tfstate"
                    env.TF_BUILD_SUFFIX = buildSuffix

                    def ecrAccountId = env.ECR_REGISTRY.split('\\.')[0]

                    writeFile file: "terraform/ci-${env.BUILD_NUMBER}.tfvars", text: """\
                    region         = "ap-south-1"
                    name_suffix    = "${buildSuffix}"
                    environment    = "test"
                    instance_type  = "t3a.micro"
                    key_name       = "ted-search-ic"
                    ecr_repo_url       = "${env.ECR_REGISTRY}/${env.IMAGE_NAME}"
                    proxy_ecr_repo_url = "${env.ECR_REGISTRY}/${env.PROXY_IMAGE_NAME}"
                    ecr_account_id = "${ecrAccountId}"
                    image_tag      = "${env.BUILD_NUMBER}"
                    git_branch     = "${env.BRANCH_NAME}"
                    allowed_ssh_cidrs = []
                    """

                    sh """
                        cd terraform && \
                        terraform init -reconfigure \
                            -backend-config="key=${stateKey}"
                    """

                    sh """
                        cd terraform && \
                        terraform apply -auto-approve \
                            -var-file="ci-${env.BUILD_NUMBER}.tfvars"
                    """

                    env.TEST_INSTANCE_IP = sh(
                        returnStdout: true,
                        script: "cd terraform && terraform output -raw instance_public_ip"
                    ).trim()

                    env.TEST_INSTANCE_ID = sh(
                        returnStdout: true,
                        script: "cd terraform && terraform output -raw instance_id"
                    ).trim()

                    echo "Test environment provisioned: IP=${env.TEST_INSTANCE_IP} ID=${env.TEST_INSTANCE_ID}"
                }
            }
            post {
                failure { script { env.FAILED_STAGE = 'Provision Test Environment' } }
            }
        }

        stage('Wait for Health') {
            when {
                expression { env.DEPLOY_TEST_ENV == 'true' && env.TEST_INSTANCE_ID }
            }
            steps {
                sh """
                    echo "Waiting for EC2 status checks on ${env.TEST_INSTANCE_ID}..."
                    MAX=20
                    for i in \$(seq 1 \$MAX); do
                        STATUS=\$(aws ec2 describe-instance-status \
                            --instance-ids ${env.TEST_INSTANCE_ID} \
                            --region ${env.AWS_REGION} \
                            --query 'InstanceStatuses[0].[SystemStatus.Status,InstanceStatus.Status]' \
                            --output text 2>/dev/null || echo "pending pending")

                        echo "Attempt \$i/\$MAX - EC2 status: \$STATUS"

                        if echo "\$STATUS" | grep -q "ok.*ok"; then
                            echo "EC2 status checks passed"
                            break
                        fi

                        if [ \$i -eq \$MAX ]; then
                            echo "ERROR: EC2 status checks did not pass after \$(( MAX * 30 ))s"
                            exit 1
                        fi
                        sleep 30
                    done
                """
                sh """
                    echo "Waiting for app health at http://${env.TEST_INSTANCE_IP}/actuator/health..."
                    MAX=20
                    for i in \$(seq 1 \$MAX); do
                        HTTP_CODE=\$(curl -s -o /dev/null -w '%{http_code}' \
                            http://${env.TEST_INSTANCE_IP}/actuator/health 2>/dev/null || echo "000")

                        echo "Attempt \$i/\$MAX - HTTP status: \$HTTP_CODE"

                        if [ "\$HTTP_CODE" = "200" ]; then
                            echo "App is healthy!"
                            curl -s http://${env.TEST_INSTANCE_IP}/actuator/health | head -c 500
                            echo ""
                            break
                        fi

                        if [ \$i -eq \$MAX ]; then
                            echo "ERROR: App did not become healthy after \$(( MAX * 30 ))s"
                            echo "Last HTTP status: \$HTTP_CODE"
                            exit 1
                        fi
                        sleep 30
                    done
                """
            }
            post {
                failure { script { env.FAILED_STAGE = 'Wait for Health' } }
            }
        }

        stage('Remote Integration Tests') {
            when {
                expression { env.DEPLOY_TEST_ENV == 'true' && env.TEST_INSTANCE_IP }
            }
            steps {
                script {
                    docker.image('python:3-slim').inside("-e HOME=/tmp") {
                        sh """
                            pip install --user requests -q
                            TARGET_URL=http://${env.TEST_INSTANCE_IP} \
                            EXPECTED_BUILD_NUMBER=${env.BUILD_NUMBER} \
                            python3 tests/test-remote.py
                        """
                    }
                }
            }
            post {
                failure { script { env.FAILED_STAGE = 'Remote Integration Tests' } }
            }
        }

        stage('Archive Artifacts') {
            steps {
                archiveArtifacts(
                    artifacts: 'app/target/*.jar, tests/test-report.json, tests/remote-test-report.json, tests/integration-test.log',
                    allowEmptyArchive: true
                )
                junit(
                    allowEmptyResults: true,
                    testResults: 'app/target/surefire-reports/**/*.xml'
                )
            }
            post {
                failure { script { env.FAILED_STAGE = 'Archive Artifacts' } }
            }
        }
    }

    post {
        always {
            script {
                // if (env.DEPLOY_TEST_ENV == 'true') {
                //     def stateKey = "terraform/ci/ted-search-${env.BUILD_NUMBER}/terraform.tfstate"
                //     sh """
                //         cd terraform && \
                //         terraform init -reconfigure \
                //             -backend-config="key=${stateKey}" && \
                //         terraform destroy -auto-approve \
                //             -var-file="ci-${env.BUILD_NUMBER}.tfvars" || true
                //     """
                // }

                def project = env.COMPOSE_PROJECT ?: "ted-ci-${env.BUILD_NUMBER}"
                sh "ECR_REPO=${env.IMAGE_NAME} PROXY_REPO=${env.PROXY_IMAGE_NAME} APP_TAG=build-${env.BUILD_NUMBER} PROXY_TAG=proxy-${env.BUILD_NUMBER} HOST_PORT=${env.HOST_PORT} docker compose -f docker-compose.yaml -p ${project} down -v || true"
            }
            cleanWs()
        }
        success {
            slackSend(color: "good", message: "✅ Build #${BUILD_NUMBER} succeeded - ${JOB_NAME} (${env.BRANCH_NAME}) (<${BUILD_URL}|Open>)", channel: "#jenkins-guy")
        }
        failure {
            slackSend(
                color: "danger",
                message: """❌ *${JOB_NAME}* - Build #${BUILD_NUMBER} failed
                    |Stage: ${env.FAILED_STAGE ?: 'Unknown'}
                    |Branch: ${env.BRANCH_NAME ?: 'Unknown'}
                    |Duration: ${currentBuild.durationString}
                    |Triggered by: ${currentBuild.getBuildCauses()[0].shortDescription}
                    |(<${BUILD_URL}|View Build>)""".stripMargin(),
                channel: "#jenkins-guy"
            )
        }
    }
}


