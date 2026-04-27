pipeline {
    agent any

    options {
        skipDefaultCheckout(true)
        timeout(time: 15, unit: 'MINUTES')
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
        AWS_REGION      = 'ap-south-1'
        COMPOSE_PROJECT = "ted-ci-${BUILD_NUMBER}"
        FAILED_STAGE    = ''
        JAVA_HOME       = '/opt/java/jdk8'
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    env.GIT_SHA     = sh(returnStdout: true, script: 'git rev-parse --short HEAD').trim()
                    env.BRANCH_SLUG = env.BRANCH_NAME.replaceAll('[^a-zA-Z0-9]', '-').toLowerCase()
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
                sh "docker build --target ted-proxy -t ${env.IMAGE_NAME}:proxy ."
            }
            post {
                failure { script { env.FAILED_STAGE = 'Build Docker Image' } }
            }
        }

        stage('Integration Test') {
            steps {
                sh "docker tag ${env.IMAGE_NAME}:build-${env.BUILD_NUMBER} ${env.IMAGE_NAME}:app"
                sh "ECR_REPO=${env.IMAGE_NAME} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} up -d"
                sh '''
                    echo "Waiting for stack to become healthy..."
                    MAX=12
                    for i in $(seq 1 $MAX); do
                        STATUS=$(docker inspect --format="{{.State.Health.Status}}" ted-app 2>/dev/null || echo "not_found")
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
                            TARGET_URL=http://ted-proxy:80 bash tests/run-tests.sh
                        '''
                    }
                }
            }
            post {
                always {
                    sh "ECR_REPO=${env.IMAGE_NAME} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} logs --no-color > tests/integration-test.log 2>&1 || true"
                    sh "ECR_REPO=${env.IMAGE_NAME} docker compose -f docker-compose.yaml -p ${env.COMPOSE_PROJECT} down -v || true"
                }
                failure { script { env.FAILED_STAGE = 'Integration Test' } }
            }
        }

        stage('Push to ECR') {
            steps {
                script {
                    sh """
                        aws ecr get-login-password --region ${env.AWS_REGION} | \\
                            docker login --username AWS --password-stdin ${env.ECR_REGISTRY}
                    """

                    def tags
                    if (env.BRANCH_NAME == 'main') {
                        tags = ['latest', "main-${env.BUILD_NUMBER}", env.GIT_SHA]
                    } else {
                        tags = ["${env.BRANCH_SLUG}-${env.BUILD_NUMBER}", env.GIT_SHA]
                    }

                    tags.each { tag ->
                        sh "docker tag ${env.IMAGE_NAME}:build-${env.BUILD_NUMBER} ${env.ECR_REGISTRY}/${env.IMAGE_NAME}:${tag}"
                        sh "docker push ${env.ECR_REGISTRY}/${env.IMAGE_NAME}:${tag}"
                    }
                }
            }
            post {
                failure { script { env.FAILED_STAGE = 'Push to ECR' } }
            }
        }

        stage('Archive Artifacts') {
            steps {
                archiveArtifacts(
                    artifacts: 'app/target/*.jar, tests/test-report.json, tests/integration-test.log',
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
                def project = env.COMPOSE_PROJECT ?: "ted-ci-${env.BUILD_NUMBER}"
                sh "ECR_REPO=${env.IMAGE_NAME} docker compose -f docker-compose.yaml -p ${project} down -v || true"
            }
            cleanWs()
        }
        success {
            slackSend(color: "good", message: "✅ Build #${BUILD_NUMBER} succeeded - ${JOB_NAME} (${env.BRANCH_NAME}) (<${BUILD_URL}|Open>)", channel: "#jenkins-guy")
            slackSend(color: "good", message: "✅ Build #${BUILD_NUMBER} succeeded - ${JOB_NAME} (${env.BRANCH_NAME}) (<${BUILD_URL}|Open>)", channel: "#jenkins-itai")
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
            slackSend(
                color: "danger",
                message: """❌ *${JOB_NAME}* - Build #${BUILD_NUMBER} failed
                    |Stage: ${env.FAILED_STAGE ?: 'Unknown'}
                    |Branch: ${env.BRANCH_NAME ?: 'Unknown'}
                    |Duration: ${currentBuild.durationString}
                    |Triggered by: ${currentBuild.getBuildCauses()[0].shortDescription}
                    |(<${BUILD_URL}|View Build>)""".stripMargin(),
                channel: "#jenkins-itai"
            )
        }
    }
}
