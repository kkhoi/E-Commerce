pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS Dev') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp-dev', contextName: '', credentialsId: 'eks', namespace: 'webapps-dev', serverUrl: 'https://18859349CBE381011920BB5A839F1616.gr7.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl create namespace webapps-dev"
                    sh "kubectl apply -f config/svc.yml"
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps-dev"
                    
                }
            }
        }
        stage('Deploy To EKS Prod') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp-prod', contextName: '', credentialsId: 'eks', namespace: 'webapps-prod', serverUrl: 'https://9BAB750A0475590F6F07AE791B86392A.sk1.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps-prod"
                    
                }
            }
        }
    }
}
