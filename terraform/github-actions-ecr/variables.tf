variable "github_repository" {
  description = "역할을 맡을 수 있는 GitHub 저장소 (owner/name)"
  type        = string
  default     = "kshelp/tf-apps"
}

variable "github_branch" {
  description = "역할을 맡을 수 있는 브랜치. push·workflow_dispatch 모두 이 브랜치에서 실행되어야 한다"
  type        = string
  default     = "main"
}

variable "role_name" {
  description = "생성할 IAM 역할 이름"
  type        = string
  default     = "github-actions-tf-apps-ecr"
}

variable "ecr_repository_names" {
  description = "push를 허용할 ECR 리포지토리 이름 (ECR_REPO_PREFIX 포함, 예: [\"myproj/web\", \"myproj/was\"])"
  type        = list(string)
  default     = ["web", "was"]
}

variable "create_oidc_provider" {
  description = "GitHub OIDC 공급자를 새로 만들지 여부. 계정에 이미 있으면 false (계정당 하나만 만들 수 있다)"
  type        = bool
  default     = true
}

variable "tags" {
  description = "생성 리소스에 붙일 태그"
  type        = map(string)
  default     = {}
}
