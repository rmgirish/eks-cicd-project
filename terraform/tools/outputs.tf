output "jenkins_public_ip" {
  description = "Fixed public IP of the Jenkins/SonarQube server"
  value       = aws_eip.cicd.public_ip
}

output "jenkins_url" {
  description = "Open this in your browser after the setup script finishes (about 5 minutes)"
  value       = "http://${aws_eip.cicd.public_ip}:8080"
}

output "sonarqube_url" {
  description = "SonarQube URL (default login is admin / admin, then it asks for a new password)"
  value       = "http://${aws_eip.cicd.public_ip}:9000"
}

output "jenkins_role_arn" {
  description = "IAM role used by Jenkins. Pass this role name to terraform/eks for the access entry."
  value       = aws_iam_role.jenkins.arn
}

output "ssh_command" {
  description = "SSH command (needs var.key_name; without a key use EC2 Instance Connect in the console)"
  value       = "ssh -i <your-key.pem> ubuntu@${aws_eip.cicd.public_ip}"
}
