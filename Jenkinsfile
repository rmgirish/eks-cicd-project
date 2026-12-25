// Declarative Jenkins pipeline for the React app.
// Flow: Clean -> Checkout -> Test -> Build -> Scan -> Quality Gate -> Docker -> Push -> Deploy to EKS.
// Secrets are NOT in this file: Docker Hub and SonarQube come from Jenkins credentials,
// and AWS access comes from the IAM role attached to the Jenkins EC2 instance.
pipeline {
    agent any

    environment {
        // ---- Change these values for your setup ----
        DOCKERHUB_USER   = 'rmgirish'            // <-- your Docker Hub username
        APP_NAME         = 'react-eks-app'       // Docker Hub repository name
        AWS_REGION       = 'ap-south-1'
        EKS_CLUSTER_NAME = 'eks-cicd-cluster'
        K8S_NAMESPACE    = 'react-app'
        K8S_DEPLOYMENT   = 'react-app'
        K8S_SERVICE      = 'react-app'

        // ---- Jenkins credential IDs (created in the Jenkins UI) ----
        DOCKERHUB_CRED_ID = 'dockerhub-credentials' // Username with password
        SONAR_SERVER_NAME = 'sonarqube'             // Name in Manage Jenkins -> System -> SonarQube servers
    }

    stages {
        // 1. Remove old files so every build starts clean.
        stage('Clean Workspace') {
            steps {
                cleanWs()
            }
        }

        // 2. Clone the repository that triggered this build.
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    // Image tag = build number + short Git commit. Never only "latest".
                    def shortSha = sh(returnStdout: true, script: 'git rev-parse --short=7 HEAD').trim()
                    env.IMAGE_TAG = "${env.BUILD_NUMBER}-${shortSha}"
                    env.IMAGE_REPO = "${env.DOCKERHUB_USER}/${env.APP_NAME}"
                    echo "Image for this build: ${env.IMAGE_REPO}:${env.IMAGE_TAG}"
                }
            }
        }

        // 3. Install exact dependency versions from package-lock.json.
        stage('npm ci') {
            steps {
                dir('app') {
                    sh 'npm ci'
                }
            }
        }

        // 4. Run unit tests and collect coverage (writes app/coverage/lcov.info).
        stage('Unit Test') {
            steps {
                dir('app') {
                    sh 'npm run test:coverage'
                }
            }
        }

        // 5. Build the production bundle (writes app/dist).
        stage('Build') {
            steps {
                dir('app') {
                    sh 'npm run build'
                }
            }
        }

        // 6. Send code and coverage to SonarQube (settings are in sonar-project.properties).
        stage('SonarQube Scan') {
            steps {
                withSonarQubeEnv(env.SONAR_SERVER_NAME) {
                    sh 'sonar-scanner -Dsonar.host.url="$SONAR_HOST_URL" -Dsonar.token="${SONAR_TOKEN:-$SONAR_AUTH_TOKEN}"'
                }
            }
        }

        // 7. Wait for the SonarQube webhook. A failed quality gate fails the build.
        stage('Quality Gate') {
            steps {
                timeout(time: 10, unit: 'MINUTES') {
                    waitForQualityGate abortPipeline: true
                }
            }
        }

        // 8. Build the Docker image and tag it twice: unique tag + latest.
        stage('Docker Build') {
            steps {
                sh 'docker build -t "$IMAGE_REPO:$IMAGE_TAG" -t "$IMAGE_REPO:latest" -f Dockerfile .'
            }
        }

        // 9. Fail the build on HIGH or CRITICAL vulnerabilities that have a fix.
        stage('Trivy Scan') {
            steps {
                sh '''
                    trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --no-progress "$IMAGE_REPO:$IMAGE_TAG"
                '''
            }
        }

        // 10. Push both tags to Docker Hub using the Jenkins credential.
        stage('Docker Push') {
            steps {
                withCredentials([usernamePassword(
                    credentialsId: env.DOCKERHUB_CRED_ID,
                    usernameVariable: 'DOCKERHUB_USERNAME',
                    passwordVariable: 'DOCKERHUB_PASSWORD'
                )]) {
                    sh '''
                        echo "$DOCKERHUB_PASSWORD" | docker login -u "$DOCKERHUB_USERNAME" --password-stdin
                        docker push "$IMAGE_REPO:$IMAGE_TAG"
                        docker push "$IMAGE_REPO:latest"
                        docker logout
                    '''
                }
            }
        }

        // 11. Check that the AWS CLI works with the EC2 instance role (no static keys).
        stage('Verify AWS CLI') {
            steps {
                sh '''
                    aws --version
                    aws sts get-caller-identity
                '''
            }
        }

        // 12. Write a kubeconfig for the EKS cluster using the instance role.
        stage('Connect to EKS') {
            steps {
                sh '''
                    aws eks update-kubeconfig --region "$AWS_REGION" --name "$EKS_CLUSTER_NAME"
                    kubectl cluster-info
                    kubectl get nodes
                '''
            }
        }

        // 13. Apply the manifests. The image tag is filled in with sed at deploy time.
        stage('Deploy') {
            steps {
                sh '''
                    set -e
                    kubectl apply -f k8s/namespace.yaml
                    kubectl apply -f k8s/service.yaml
                    sed "s|__IMAGE__|$IMAGE_REPO:$IMAGE_TAG|g" k8s/deployment.yaml | kubectl apply -f -
                '''
            }
        }

        // 14. Wait for the rolling update. If it fails, roll back and fail the build.
        stage('Verify Rollout') {
            steps {
                script {
                    try {
                        sh 'kubectl -n "$K8S_NAMESPACE" rollout status deployment/"$K8S_DEPLOYMENT" --timeout=180s'
                    } catch (err) {
                        rollbackDeployment('Rollout failed')
                        error("Rollout verification failed: ${err.message}")
                    }
                }
            }
        }

        // 15. Call /health through the Service. If it fails, roll back and fail the build.
        stage('Health Check') {
            steps {
                script {
                    try {
                        sh '''
                            set -e
                            # Forward a local port on the Jenkins host to the LoadBalancer Service.
                            kubectl -n "$K8S_NAMESPACE" port-forward svc/"$K8S_SERVICE" 18080:80 >/tmp/port-forward.log 2>&1 &
                            PF_PID=$!
                            trap 'kill $PF_PID 2>/dev/null || true' EXIT

                            # Retry because the app needs a few seconds to start.
                            ok=0
                            for i in $(seq 1 20); do
                                if curl -fsS http://127.0.0.1:18080/health > /tmp/health.txt 2>/dev/null; then
                                    ok=1
                                    break
                                fi
                                sleep 2
                            done
                            cat /tmp/health.txt || true
                            [ "$ok" = "1" ] || exit 1

                            # SPA routing check: an unknown path must still return index.html.
                            curl -fsS http://127.0.0.1:18080/some/spa/route | grep -q '<div id="root">'
                        '''
                    } catch (err) {
                        rollbackDeployment('Health check failed')
                        error("Health check failed: ${err.message}")
                    }
                }
            }
        }
    }

    post {
        success {
            echo "Deployed ${env.IMAGE_REPO}:${env.IMAGE_TAG} to EKS cluster ${env.EKS_CLUSTER_NAME}."
        }
        failure {
            echo "Pipeline failed. If the failure was in Verify Rollout or Health Check, the Deployment was rolled back automatically."
        }
    }
}

// Rolls the Deployment back to the previous revision and waits until it is ready again.
// On the very first deploy there is no old revision, so "rollout undo" may fail; we ignore that.
def rollbackDeployment(String reason) {
    echo "!! ${reason}. Rolling back ${env.K8S_DEPLOYMENT} in namespace ${env.K8S_NAMESPACE}."
    sh '''
        set +e
        kubectl -n "$K8S_NAMESPACE" rollout undo deployment/"$K8S_DEPLOYMENT"
        kubectl -n "$K8S_NAMESPACE" rollout status deployment/"$K8S_DEPLOYMENT" --timeout=180s
    '''
}
