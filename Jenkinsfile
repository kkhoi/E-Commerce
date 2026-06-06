pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS Dev') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp-dev', contextName: '', credentialsId: 'eks', namespace: 'webapps-dev', serverUrl: 'https://DA7518E0A64BAB25631B1E5536FCB2C0.gr7.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps-dev"
                    
                }
            }
        }
    }
}
