variable "github_repository" {
  description = "역할을 맡을 수 있는 GitHub 저장소 (owner/name)"
  type        = string
  default     = "kshelp/tf-apps"
}

# GitHub가 OIDC 토큰의 sub에 owner·저장소 ID를 넣는 "immutable subject" 형식을 쓰는 저장소용.
# 값 확인: curl -s https://api.github.com/repos/<owner>/<repo>/actions/oidc/customization/sub 의 sub_claim_prefix
# 예: "repo:kshelp@21115109/tf-apps@1476221536". 빈 문자열이면 기존 형식(repo:<owner>/<repo>)만 허용한다.
variable "github_sub_claim_prefix" {
  description = "OIDC sub 클레임 접두어 (immutable subject 형식). 기존 형식 repo:<owner>/<repo>와 함께 허용한다"
  type        = string
  default     = "repo:kshelp@21115109/tf-apps@1476221536"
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
  default     = ["dev-web", "dev-was"] # 인프라(tf/ch05/5.6 ecr.tf)의 <env>-<app>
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
