pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS Dev') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp', contextName: '', credentialsId: 'eks', namespace: 'webapps', serverUrl: 'https://18859349CBE381011920BB5A839F1616.gr7.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps"
                    
                }
            }
        }
    }
}
