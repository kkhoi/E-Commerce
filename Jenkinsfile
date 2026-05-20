pipeline {
    agent {
        label 'agent3'
    }
    stages {
        stage('Deploy To EKS') {
            steps {
                withKubeCredentials(kubectlCredentials: [[caCertificate: '', clusterName: 'shoppingapp-dev', contextName: '', credentialsId: 'eks', namespace: 'webapps-dev', serverUrl: 'https://9BAB750A0475590F6F07AE791B86392A.sk1.ap-southeast-1.eks.amazonaws.com']]) {
                    sh "kubectl apply -k kustomize/base/"
                    sleep 20
                    sh "kubectl get svc -n webapps-dev"
                    
                }
            }
        }
    }
}
