# tf-apps

EKS에 배포되는 web(NGINX)·was(Flask) 앱의 이미지 소스와 Argo CD용 매니페스트를 담은 저장소입니다.

## 디렉터리 구조

```
app/
  web/Dockerfile    # NGINX 이미지 (설정은 이미지에 넣지 않고 ConfigMap으로 마운트)
  was/Dockerfile    # Flask 이미지 (패키지·앱 소스를 이미지에 포함)
gitops/
  kustomization.yaml  # Argo CD가 동기화하는 진입점
  web.yaml            # web Deployment·Service (NodePort 30080)
  was.yaml            # was Deployment·Service (NodePort 30500)
  default.conf        # NGINX 설정 → ConfigMap web-nginx로 생성
.github/workflows/
  docker-publish.yml  # web·was 이미지를 빌드해 ECR에 push
```

요청 흐름: ALB → web 노드 :30080 → NGINX 파드 :80 → NLB `was.cloud.local:5000` → was 노드 :30500 → Flask 파드 :5000

## 이미지 빌드·배포 (GitHub Actions)

[`docker-publish.yml`](.github/workflows/docker-publish.yml)이 web·was 이미지를 빌드해 Amazon ECR에 push합니다.

### 동작 방식

1. **실행 조건**: `main` 브랜치에 아래 경로의 변경이 push될 때, 또는 Actions 화면에서 수동 실행(`workflow_dispatch`)할 때
   - `app/**`
   - `gitops/web.yaml`, `gitops/was.yaml`
   - `.github/workflows/docker-publish.yml`
2. **앱별 병렬 빌드**: matrix로 `web`, `was`를 각각 처리합니다. 한쪽이 실패해도 다른 쪽은 계속 진행합니다.
3. **태그 결정**: `gitops/<app>.yaml`의 Deployment `image` 값에서 태그를 읽습니다 (예: `was:1.0.0` → `1.0.0`).
   Argo CD는 이미지 이름(`web`, `was`)만 ECR 주소로 바꾸고 태그는 매니페스트 값을 그대로 쓰기 때문에, CI도 같은 태그로 push합니다.
4. **AWS 인증**: GitHub OIDC로 IAM 역할을 맡아 ECR에 로그인합니다 (Access Key 저장 불필요).
5. **중복 태그 건너뛰기**: 같은 태그가 이미 ECR에 있으면 덮어쓰지 않고 경고를 남긴 뒤 건너뜁니다. 같은 태그는 항상 같은 내용을 가리키게 됩니다.
6. **빌드·push**: `app/<app>`을 컨텍스트로 `linux/amd64`(EKS 노드가 x86_64) 이미지를 빌드해 `<ECR 레지스트리>/<접두어><app>:<태그>`로 push합니다. 빌드 캐시는 GitHub Actions 캐시를 앱별로 사용합니다.

### 이미지 변경 절차

1. `app/<app>/`의 Dockerfile 등을 수정합니다.
2. `gitops/<app>.yaml`의 이미지 태그를 올립니다 (예: `was:1.0.0` → `was:1.0.1`).
3. 두 변경을 함께 커밋해 `main`에 push합니다.
4. CI가 새 태그로 ECR에 push하고, Argo CD가 매니페스트 변경을 감지해 클러스터에 반영합니다.

> **주의**
>
> - 태그를 올리지 않고 `app/`만 바꾸면 이미지는 빌드되지 않습니다 (기존 태그가 있으므로 건너뜀). Actions 실행 결과의 경고 메시지를 확인하세요.
> - Argo CD가 CI보다 먼저 동기화하면 이미지 push가 끝날 때까지 파드가 잠시 `ImagePullBackOff` 상태가 될 수 있습니다. push가 끝나면 자동으로 다시 받아 정상화됩니다.
> - NGINX 설정만 바꿀 때는 이미지를 다시 빌드할 필요가 없습니다. `gitops/default.conf`를 고쳐 push하면 ConfigMap 이름(해시)이 바뀌어 web 파드가 새 설정으로 다시 만들어집니다.

### 사전 설정

저장소의 **Settings → Secrets and variables → Actions**에서 설정합니다.

| 종류     | 이름                | 필수   | 설명                                                                                   |
| -------- | ------------------- | ------ | -------------------------------------------------------------------------------------- |
| Secret   | `AWS_ROLE_ARN`    | 예     | GitHub OIDC를 신뢰하고 ECR push 권한이 있는 IAM 역할 ARN                               |
| Variable | `AWS_REGION`      | 아니요 | ECR 리전. 기본값 `ap-northeast-2`                                                    |
| Variable | `ECR_REPO_PREFIX` | 아니요 | ECR 리포지토리 이름 접두어. 예: `myproj/` → `myproj/web`. 비우면 `web`, `was` |

설정은 아래 순서로 진행합니다. 1~3은 AWS에서, 4는 GitHub에서 합니다.

1. AWS에 GitHub OIDC 공급자 등록
2. IAM 역할 생성 (신뢰 정책 + ECR push 권한) → 역할 ARN 확인
3. ECR 리포지토리 이름 확인 → `ECR_REPO_PREFIX` 값 결정
4. GitHub에 Secret·Variable 등록
5. 워크플로 수동 실행으로 확인

아래 예시의 `<ACCOUNT_ID>`는 AWS 계정 ID(12자리)로 바꿉니다. 계정 ID는 `aws sts get-caller-identity --query Account --output text`로 확인할 수 있습니다.

#### 1. GitHub OIDC 공급자 등록

GitHub Actions가 Access Key 없이 AWS 임시 자격 증명을 받으려면 AWS 계정에 GitHub의 OIDC 공급자가 등록되어 있어야 합니다. **계정당 한 번만** 등록하면 됩니다.

이미 등록되어 있는지 확인합니다.

```bash
aws iam list-open-id-connect-providers
# 결과에 ".../oidc-provider/token.actions.githubusercontent.com" 이 있으면 2단계로 넘어갑니다.
```

**콘솔에서 등록**

1. IAM 콘솔 → **자격 증명 공급자(Identity providers)** → **공급자 추가(Add provider)**
2. 공급자 유형: **OpenID Connect**
3. 공급자 URL: `https://token.actions.githubusercontent.com`
4. 대상(Audience): `sts.amazonaws.com`
5. **공급자 추가** 클릭

**CLI로 등록**

```bash
aws iam create-open-id-connect-provider \
  --url https://token.actions.githubusercontent.com \
  --client-id-list sts.amazonaws.com
```

#### 2. IAM 역할 생성

워크플로가 맡을(AssumeRole) 역할을 만듭니다. 여기서는 역할 이름을 `github-actions-tf-apps-ecr`로 합니다.

**신뢰 정책** (`trust-policy.json`): 이 저장소(`kshelp/tf-apps`)의 `main` 브랜치에서 실행된 워크플로만 이 역할을 맡을 수 있게 제한합니다. `push`와 `workflow_dispatch` 모두 `main`에서 실행되므로 이 조건으로 충분합니다.

> `sub` 값은 두 가지 형식을 함께 허용합니다. 이 저장소는 GitHub의 **immutable subject** 형식을 써서, 토큰의 `sub`에 owner·저장소 ID가 들어갑니다 (`repo:kshelp@21115109/tf-apps@1476221536:...`). 기존 형식(`repo:kshelp/tf-apps:...`)만 적으면 `Not authorized to perform sts:AssumeRoleWithWebIdentity` 오류가 납니다. 실제 접두어는 아래 명령의 `sub_claim_prefix`로 확인합니다.
>
> ```bash
> curl -s https://api.github.com/repos/kshelp/tf-apps/actions/oidc/customization/sub
> ```

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
          "token.actions.githubusercontent.com:sub": [
            "repo:kshelp/tf-apps:ref:refs/heads/main",
            "repo:kshelp@21115109/tf-apps@1476221536:ref:refs/heads/main"
          ]
        }
      }
    }
  ]
}
```

**권한 정책** (`ecr-push-policy.json`): 로그인 토큰 발급은 리소스를 지정할 수 없어 `*`로 두고, 나머지는 web·was 리포지토리로 제한합니다. 리전과 리포지토리 이름은 실제 값으로 바꿉니다. `ECR_REPO_PREFIX`를 쓰면 `repository/myproj/web`처럼 접두어를 포함해 적습니다.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "EcrLogin",
      "Effect": "Allow",
      "Action": "ecr:GetAuthorizationToken",
      "Resource": "*"
    },
    {
      "Sid": "EcrPush",
      "Effect": "Allow",
      "Action": [
        "ecr:DescribeImages",
        "ecr:BatchCheckLayerAvailability",
        "ecr:BatchGetImage",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage"
      ],
      "Resource": [
        "arn:aws:ecr:ap-northeast-2:<ACCOUNT_ID>:repository/web",
        "arn:aws:ecr:ap-northeast-2:<ACCOUNT_ID>:repository/was"
      ]
    }
  ]
}
```

**CLI로 생성**

```bash
aws iam create-role \
  --role-name github-actions-tf-apps-ecr \
  --assume-role-policy-document file://trust-policy.json

aws iam put-role-policy \
  --role-name github-actions-tf-apps-ecr \
  --policy-name ecr-push \
  --policy-document file://ecr-push-policy.json

# 4단계에서 쓸 역할 ARN 확인
aws iam get-role --role-name github-actions-tf-apps-ecr --query Role.Arn --output text
# 예: arn:aws:iam::<ACCOUNT_ID>:role/github-actions-tf-apps-ecr
```

**콘솔에서 생성**

1. IAM 콘솔 → **역할(Roles)** → **역할 생성(Create role)**
2. 신뢰할 수 있는 엔터티 유형: **웹 자격 증명(Web identity)**
3. 자격 증명 공급자: `token.actions.githubusercontent.com`, 대상: `sts.amazonaws.com`
4. GitHub 조직: `kshelp`, 리포지토리: `tf-apps`, 브랜치: `main` 입력 → **다음**
5. 권한 추가 화면은 건너뛰고 역할 이름(`github-actions-tf-apps-ecr`)을 입력해 생성
6. 생성된 역할 → **권한 추가** → **인라인 정책 생성** → JSON 탭에 위 권한 정책을 붙여 넣고 저장
7. 역할 요약 화면의 **ARN**을 복사해 둡니다

**Terraform으로 생성 (1·2단계 한 번에)**

[`terraform/github-actions-ecr/`](terraform/github-actions-ecr/) 모듈이 OIDC 공급자, 신뢰 정책, ECR push 권한, 역할을 한꺼번에 만듭니다. 인프라 저장소(`argocd.tf`가 있는 곳)에서 모듈로 불러 씁니다.

```hcl
module "github_actions_ecr" {
  source = "git::https://github.com/kshelp/tf-apps.git//terraform/github-actions-ecr?ref=main"

  github_repository    = "kshelp/tf-apps"
  github_branch        = "main"
  ecr_repository_names = ["dev-web", "dev-was"] # 인프라 ecr.tf의 <env>-<app>, ECR_REPO_PREFIX = "dev-"

  # 계정에 GitHub OIDC 공급자가 이미 있으면 false (1단계 확인 결과)
  create_oidc_provider = true
}

output "github_actions_role_arn" {
  value = module.github_actions_ecr.role_arn # → GitHub Secret AWS_ROLE_ARN
}
```

| 변수                        | 기본값                                      | 설명                                                                                                 |
| --------------------------- | ------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `github_repository`       | `kshelp/tf-apps`                          | 역할을 맡을 수 있는 저장소                                                                           |
| `github_sub_claim_prefix` | `repo:kshelp@21115109/tf-apps@1476221536` | immutable subject 형식의 `sub` 접두어. 기존 형식과 함께 허용합니다. 빈 문자열이면 기존 형식만 허용 |
| `github_branch`           | `main`                                    | 역할을 맡을 수 있는 브랜치                                                                           |
| `role_name`               | `github-actions-tf-apps-ecr`              | IAM 역할 이름                                                                                        |
| `ecr_repository_names`    | `["dev-web", "dev-was"]`                  | push를 허용할 리포지토리 이름 (접두어 포함)                                                          |
| `create_oidc_provider`    | `true`                                    | OIDC 공급자 생성 여부. 이미 있으면 `false`로 두면 기존 것을 조회해 씁니다                          |
| `tags`                    | `{}`                                      | 생성 리소스 태그                                                                                     |

- 리전과 계정 ID는 모듈을 호출하는 쪽의 AWS provider 설정을 따릅니다. ECR 리포지토리가 있는 리전으로 provider를 설정하세요.
- ECR 리포지토리 ARN은 이름으로 직접 만들기 때문에, 같은 구성에서 `aws_ecr_repository`를 함께 만들어도 됩니다.
- AWS provider 6.0 이상이 필요합니다.

`terraform apply` 후 `terraform output github_actions_role_arn` 값을 4단계에서 사용합니다.

#### 3. ECR 리포지토리 이름 확인 (`ECR_REPO_PREFIX`)

워크플로는 리포지토리를 만들지 않으므로, ECR에 리포지토리가 **미리 있어야** 합니다 (보통 Terraform으로 생성). 실제 이름을 확인합니다.

```bash
aws ecr describe-repositories --region ap-northeast-2 \
  --query 'repositories[].repositoryName' --output table
```

이 이름은 Terraform `argocd.tf`의 `kustomize.images`(예: `web=<ACCOUNT_ID>.dkr.ecr.ap-northeast-2.amazonaws.com/myproj/web`)에 쓰인 주소와 같아야 합니다. Argo CD가 그 주소에서 이미지를 받기 때문에, CI가 다른 리포지토리에 push하면 배포에 반영되지 않습니다.

| ECR 리포지토리 이름            | `ECR_REPO_PREFIX` 값        |
| ------------------------------ | ----------------------------- |
| `web`, `was`               | 설정하지 않음                 |
| `myproj/web`, `myproj/was` | `myproj/` (끝의 `/` 포함) |
| `myproj-web`, `myproj-was` | `myproj-`                   |

#### 4. GitHub에 Secret·Variable 등록

**웹 화면에서 등록**

1. GitHub에서 `kshelp/tf-apps` 저장소 → **Settings**
2. 왼쪽 메뉴 **Secrets and variables** → **Actions**
3. **Secrets** 탭 → **New repository secret**
   - Name: `AWS_ROLE_ARN`
   - Secret: 2단계에서 복사한 역할 ARN (예: `arn:aws:iam::<ACCOUNT_ID>:role/github-actions-tf-apps-ecr`)
   - **Add secret** 클릭
4. **Variables** 탭 → **New repository variable** (필요한 것만)
   - `AWS_REGION`: ECR 리전이 `ap-northeast-2`가 아닐 때만 등록 (예: `us-east-1`)
   - `ECR_REPO_PREFIX`: 3단계에서 접두어가 필요할 때만 등록 (예: `myproj/`)

GitHub는 빈 값의 Variable을 만들 수 없습니다. 기본값을 쓰려면 Variable을 **등록하지 않으면** 됩니다.

**gh CLI로 등록**

```bash
gh secret set AWS_ROLE_ARN --repo kshelp/tf-apps \
  --body "arn:aws:iam::<ACCOUNT_ID>:role/github-actions-tf-apps-ecr"

# 필요할 때만
gh variable set AWS_REGION --repo kshelp/tf-apps --body "ap-northeast-2"
gh variable set ECR_REPO_PREFIX --repo kshelp/tf-apps --body "myproj/"

# 확인
gh secret list --repo kshelp/tf-apps
gh variable list --repo kshelp/tf-apps
```

#### 5. 동작 확인

1. 저장소 → **Actions** → **Build and Push Images to ECR** → **Run workflow** (브랜치 `main`)
2. `image (web)`, `image (was)` 작업이 모두 성공하는지 확인합니다.
3. ECR에 이미지가 올라갔는지 확인합니다.

   ```bash
   aws ecr describe-images --repository-name was --region ap-northeast-2 \
     --query 'imageDetails[].imageTags' --output text
   ```

자주 나오는 오류

| 오류 메시지                                                      | 원인과 해결                                                                                                                                                                                                                                                                                                                                                                                                |
| ---------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity`      | 신뢰 정책의 `sub`가 GitHub가 보내는 값과 다릅니다. 이 저장소는 immutable subject 형식(`repo:kshelp@21115109/tf-apps@1476221536:ref:refs/heads/main`)을 쓰므로 이 값이 신뢰 정책에 있어야 합니다. 그 밖에 저장소·브랜치가 다르거나, 1단계 OIDC 공급자가 없습니다. `repo:kshelp/tf-apps:ref:refs/heads/main` 철자와 대소문자를 확인하세요. `main` 이외의 브랜치에서 수동 실행해도 이 오류가 납니다. |
| `Input required and not supplied: role-to-assume`              | `AWS_ROLE_ARN` Secret이 없거나 이름이 다릅니다.                                                                                                                                                                                                                                                                                                                                                          |
| `RepositoryNotFoundException` / `name unknown`               | ECR 리포지토리 이름 또는 `ECR_REPO_PREFIX`가 실제와 다르거나, `AWS_REGION`이 리포지토리가 있는 리전과 다릅니다.                                                                                                                                                                                                                                                                                        |
| push 단계에서 `denied: ... not authorized to perform: ecr:...` | 권한 정책의 `Resource` ARN(리전·계정·리포지토리 이름)이 실제와 다릅니다.                                                                                                                                                                                                                                                                                                                               |
| 빌드를 건너뛰었다는 경고                                         | 같은 태그가 이미 ECR에 있습니다. `gitops/<app>.yaml`의 태그를 올리세요.                                                                                                                                                                                                                                                                                                                                  |

## Terraform과 맞물리는 값

- `web.yaml` / `was.yaml`의 `nodePort`(30080 / 30500)는 로드 밸런서 대상 그룹 포트와 같아야 하며, Argo CD Application이 Terraform 변수(`web_node_port` / `was_node_port`)로 덮어씁니다 (`argocd.tf`의 `kustomize.patches`).
- 이미지 이름 `web`, `was`는 Argo CD Application이 ECR 주소로 바꿉니다 (`argocd.tf`의 `kustomize.images`). `ECR_REPO_PREFIX`는 이 ECR 주소와 일치하도록 설정해야 합니다.
