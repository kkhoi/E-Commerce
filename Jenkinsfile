pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp', contextName: '', credentialsId: 'eks', namespace: 'webapps', serverUrl: 'https://505D70EBC069CE009A1E7D2B0C1A7ECD.gr7.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps"
                    
                }
            }
        }
    }
}
