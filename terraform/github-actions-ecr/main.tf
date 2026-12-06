# GitHub Actions(docker-publish.yml)가 OIDC로 맡아 ECR에 이미지를 push하는 IAM 역할
# README "사전 설정 > 1. GitHub OIDC 공급자 등록", "2. IAM 역할 생성"을 Terraform으로 옮긴 것

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  oidc_host = "token.actions.githubusercontent.com"

  # 예: kshelp/tf-apps → github-actions-tf-apps-ecr
  role_name = coalesce(var.role_name, "github-actions-${split("/", var.github_repository)[1]}-ecr")

  # 허용할 sub 클레임: 기존 형식(repo:<owner>/<repo>)과 immutable subject 형식(repo:<owner>@<id>/<repo>@<id>)
  # StringEquals에 값을 여러 개 주면 그중 하나만 맞아도 된다(OR)
  github_sub_claims = [
    for prefix in compact(["repo:${var.github_repository}", var.github_sub_claim_prefix]) :
    "${prefix}:ref:refs/heads/${var.github_branch}"
  ]

  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn

  # 리포지토리를 data 소스로 조회하지 않고 ARN을 직접 만든다.
  # 같은 구성에서 ECR 리포지토리를 함께 만들 때도 첫 apply가 실패하지 않게 하기 위함
  ecr_repository_arns = [
    for name in var.ecr_repository_names :
    "arn:${data.aws_partition.current.partition}:ecr:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:repository/${name}"
  ]
}

# ---------- 1. GitHub OIDC 공급자 (계정당 하나) ----------
resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
  # thumbprint_list 생략: AWS가 GitHub OIDC의 인증서를 자체 신뢰 CA로 검증한다

  tags = var.tags
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1

  url = "https://${local.oidc_host}"
}

# ---------- 2. IAM 역할: 신뢰 정책 ----------
# 이 저장소의 지정 브랜치에서 실행된 워크플로만 역할을 맡을 수 있다
data "aws_iam_policy_document" "trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = local.github_sub_claims
    }
  }
}

resource "aws_iam_role" "github_actions_ecr" {
  name                 = local.role_name
  description          = "GitHub Actions (${var.github_repository}) ECR push"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600

  tags = var.tags
}

# ---------- 2. IAM 역할: ECR push 권한 ----------
data "aws_iam_policy_document" "ecr_push" {
  # 로그인 토큰 발급은 리소스를 지정할 수 없다
  statement {
    sid       = "EcrLogin"
    effect    = "Allow"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid    = "EcrPush"
    effect = "Allow"
    actions = [
      "ecr:DescribeImages", # 같은 태그가 있는지 확인 (Check existing tag 단계)
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = local.ecr_repository_arns
  }
}

resource "aws_iam_role_policy" "ecr_push" {
  name   = "ecr-push"
  role   = aws_iam_role.github_actions_ecr.id
  policy = data.aws_iam_policy_document.ecr_push.json
}
