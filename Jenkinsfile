pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS Dev') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp-dev', contextName: '', credentialsId: 'eks', namespace: 'webapps-dev', serverUrl: 'https://99E27672704C06F0A8891C48742373B8.gr7.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps-dev"
                    
                }
            }
        }
    }
}
