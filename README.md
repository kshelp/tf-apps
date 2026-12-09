# 5.7 GitOps 적용

EKS에 배포되는 web(NGINX)·was(Flask) 앱의 이미지 소스와 Argo CD용 매니페스트를 담은 저장소입니다. VPC·EKS·ECR·Argo CD 같은 인프라와 GitHub Actions가 ECR에 push할 때 쓰는 IAM 역할은 별도 저장소(`tf`)의 Terraform이 만듭니다.

## 5.7.1 디렉터리 구조

```
app/
  web/Dockerfile    # NGINX 이미지 (설정은 이미지에 넣지 않고 ConfigMap으로 마운트)
  was/Dockerfile    # Flask 이미지 (패키지·앱 소스를 이미지에 포함)
gitops/
  kustomization.yaml  # Argo CD가 동기화하는 진입점
  web.yaml            # web Deployment·Service (NodePort 30080)
  was.yaml            # was Deployment·Service (NodePort 30500)
  web-monitor.yaml    # web의 NGINX 메트릭을 Prometheus가 수집하게 하는 PodMonitor
  default.conf        # NGINX 프록시 설정 ┐
  status.conf         # NGINX 상태 페이지 ┴→ ConfigMap web-nginx로 생성
.github/workflows/
  docker-publish.yml  # web·was 이미지를 빌드해 ECR에 push
```

요청 흐름: ALB → web 노드 :30080 → NGINX 파드 :80 → NLB `was.cloud.local:5000` → was 노드 :30500 → Flask 파드 :5000

배포 흐름: `main`에 push → GitHub Actions가 이미지를 빌드해 ECR에 push, Argo CD가 `gitops/`를 클러스터에 동기화 → 노드가 ECR에서 이미지를 pull

메트릭 흐름: Prometheus → web 파드 :9113 (exporter 사이드카) → `127.0.0.1:8081/stub_status` (NGINX)

> `web-monitor.yaml`의 PodMonitor는 Prometheus Operator의 CRD입니다. 이 CRD가 없는 클러스터에서는 Argo CD 동기화가 실패합니다. CRD는 `tf` 저장소의 `ch05/5.8`(`monitoring.tf`)이 설치하며, `ch05/5.6` 구성에는 없습니다. Prometheus 없이 쓰려면 `kustomization.yaml`의 `resources`에서 `web-monitor.yaml`을 빼세요.

## 5.7.2 이미지 빌드·배포 (GitHub Actions)

[`docker-publish.yml`](.github/workflows/docker-publish.yml)이 web·was 이미지를 빌드해 Amazon ECR에 push합니다.

### 1) 동작 방식

1. **실행 조건**: `main` 브랜치에 아래 경로의 변경이 push될 때, 또는 Actions 화면에서 수동 실행(`workflow_dispatch`)할 때
   - `app/**`
   - `gitops/web.yaml`, `gitops/was.yaml`
   - `.github/workflows/docker-publish.yml`
2. **앱별 병렬 빌드**: matrix로 `web`, `was`를 각각 처리합니다. 한쪽이 실패해도 다른 쪽은 계속 진행합니다.
3. **태그 결정**: `gitops/<app>.yaml`의 Deployment `image` 값에서 태그를 읽습니다 (예: `was:1.0.0` → `1.0.0`).
   Argo CD는 이미지 이름(`web`, `was`)만 ECR 주소로 바꾸고 태그는 매니페스트 값을 그대로 쓰기 때문에, CI도 같은 태그로 push합니다.
   태그는 **첫 번째 컨테이너**(`containers[0]`)에서 읽으므로, 사이드카(예: web의 `exporter`)는 앱 컨테이너 뒤에 두어야 합니다.
4. **AWS 인증**: GitHub OIDC로 IAM 역할을 맡아 ECR에 로그인합니다 (Access Key 저장 불필요).
5. **중복 태그 건너뛰기**: 같은 태그가 이미 ECR에 있으면 덮어쓰지 않고 경고를 남긴 뒤 건너뜁니다. 같은 태그는 항상 같은 내용을 가리키게 됩니다.
6. **빌드·push**: `app/<app>`을 컨텍스트로 `linux/amd64`(EKS 노드가 x86_64) 이미지를 빌드해 `<ECR 레지스트리>/<접두어><app>:<태그>`로 push합니다. 빌드 캐시는 GitHub Actions 캐시를 앱별로 사용합니다.

### 2) 이미지 변경 절차

1. `app/<app>/`의 Dockerfile 등을 수정합니다. was의 앱 소스는 이 저장소에 없고 빌드할 때 외부 Git 저장소에서 받으므로, 소스를 바꾸려면 `app/was/Dockerfile`의 `APP_COMMIT`을 새 커밋으로 바꿉니다.
2. `gitops/<app>.yaml`의 이미지 태그를 올립니다 (예: `was:1.0.0` → `was:1.0.1`).
3. 두 변경을 함께 커밋해 `main`에 push합니다.
4. CI가 새 태그로 ECR에 push하고, Argo CD가 매니페스트 변경을 감지해 클러스터에 반영합니다.

> **주의**
>
> - 태그를 올리지 않고 `app/`만 바꾸면 이미지는 빌드되지 않습니다 (기존 태그가 있으므로 건너뜀). Actions 실행 결과의 경고 메시지를 확인하세요.
> - Argo CD가 CI보다 먼저 동기화하면 이미지 push가 끝날 때까지 파드가 잠시 `ImagePullBackOff` 상태가 될 수 있습니다. push가 끝나면 자동으로 다시 받아 정상화됩니다.
> - 이전 버전으로 되돌리려면 `gitops/<app>.yaml`의 태그를 이전 값으로 바꿔 push합니다. 그 이미지가 ECR에 남아 있으면 CI는 빌드를 건너뛰고 Argo CD가 이전 이미지로 배포합니다.
> - NGINX 설정만 바꿀 때는 이미지를 다시 빌드할 필요가 없습니다. `gitops/default.conf`나 `gitops/status.conf`를 고쳐 push하면 ConfigMap 이름(해시)이 바뀌어 web 파드가 새 설정으로 다시 만들어집니다.

### 3) 사전 설정

저장소의 **Settings → Secrets and variables → Actions**에서 설정합니다.

| 종류     | 이름                | 필수   | 설명                                                                                      |
| -------- | ------------------- | ------ | ----------------------------------------------------------------------------------------- |
| Secret   | `AWS_ROLE_ARN`    | 예     | GitHub OIDC를 신뢰하고 ECR push 권한이 있는 IAM 역할 ARN                                  |
| Variable | `AWS_REGION`      | 아니요 | ECR 리전. 기본값 `ap-northeast-2`                                                       |
| Variable | `ECR_REPO_PREFIX` | 아니요 | ECR 리포지토리 이름 접두어. 예: `dev-` → `dev-web`. 등록하지 않으면 `web`, `was` |

설정은 아래 순서로 진행합니다. 1~3은 AWS에서, 4는 GitHub에서 합니다.

1. AWS에 GitHub OIDC 공급자 등록
2. IAM 역할 생성 (신뢰 정책 + ECR push 권한) → 역할 ARN 확인
3. ECR 리포지토리 이름 확인 → `ECR_REPO_PREFIX` 값 결정
4. GitHub에 Secret·Variable 등록
5. 워크플로 수동 실행으로 확인

1·2단계는 콘솔·CLI로 직접 하거나, [Terraform으로 한 번에](#terraform으로-생성-12단계-한-번에) 할 수 있습니다. 두 방법 중 하나만 쓰세요. 같은 이름의 역할을 두 번 만들 수는 없습니다.

아래 예시의 `<ACCOUNT_ID>`는 AWS 계정 ID(12자리)로 바꿉니다. 계정 ID는 `aws sts get-caller-identity --query Account --output text`로 확인할 수 있습니다.

#### (1) GitHub OIDC 공급자 등록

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

#### (2) IAM 역할 생성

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

**권한 정책** (`ecr-push-policy.json`): 로그인 토큰 발급은 리소스를 지정할 수 없어 `*`로 두고, 나머지는 web·was 리포지토리로 제한합니다. 리전과 리포지토리 이름은 실제 값으로 바꿉니다. 이름은 접두어(`ECR_REPO_PREFIX`)까지 포함해 적습니다. 아래는 접두어가 `dev-`인 예입니다.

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
        "arn:aws:ecr:ap-northeast-2:<ACCOUNT_ID>:repository/dev-web",
        "arn:aws:ecr:ap-northeast-2:<ACCOUNT_ID>:repository/dev-was"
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

##### Terraform으로 생성 (1·2단계 한 번에)

인프라 저장소 `tf`의 [`ch05/5.6/github_actions.tf`](https://github.com/kshelp/tf/blob/main/ch05/5.6/github_actions.tf)가 OIDC 공급자(선택), 신뢰 정책, ECR push 권한, 역할을 한꺼번에 만듭니다. 계정 공통 리소스이므로 `deployers_env` 워크스페이스(기본 `dev`)에서만 만듭니다.

- 저장소(`owner/name`)는 `gitops_repo_url`에서 가져옵니다.
- push 대상은 `environments`의 모든 환경의 `<env>-web`, `<env>-was` 리포지토리입니다.
- 역할 이름은 `github-actions-<저장소 이름>-ecr` (이 저장소는 `github-actions-tf-apps-ecr`)입니다.

`ch05/5.6/terraform.tfvars`에 다음 값을 지정합니다.

```hcl
github_create_oidc_provider = false # 계정에 OIDC 공급자가 없으면 true
github_sub_claim_prefix     = "repo:kshelp@21115109/tf-apps@1476221536"
```

`terraform apply` 후 역할 ARN을 확인합니다(4단계에서 사용).

```bash
terraform -chdir=ch05/5.6 output -raw github_actions_role_arn
```

| 변수                          | 필수   | 기본값   | 설명                                                                                      |
| ----------------------------- | ------ | -------- | ----------------------------------------------------------------------------------------- |
| `github_create_oidc_provider` | 예     | -        | `true`면 OIDC 공급자를 새로 만들고, `false`면 계정에 있는 것을 조회해 씁니다              |
| `github_sub_claim_prefix`     | 아니요 | `""`     | immutable subject 형식의 `sub` 접두어. **이 저장소에서는 꼭 지정해야 합니다**             |
| `github_branch`               | 아니요 | `main`   | 역할을 맡을 수 있는 브랜치                                                                |
| `github_actions_role_name`    | 아니요 | `null`   | IAM 역할 이름. `null`이면 `github-actions-<저장소 이름>-ecr`                              |
| `github_actions_ecr`          | 아니요 | `true`   | `false`면 역할을 만들지 않습니다                                                          |

- `github_actions_role_name`을 바꾸면 역할이 새로 만들어져 ARN도 바뀝니다. Secret `AWS_ROLE_ARN`을 다시 등록하세요.
- `github_create_oidc_provider = true`로 만든 공급자는 `terraform destroy` 때 함께 지워집니다. 같은 계정의 다른 저장소가 그 공급자를 쓰고 있다면 주의하세요.
- 5.6 dev 워크스페이스를 `terraform destroy`하면 역할도 지워집니다. 다시 `apply`하면 같은 이름으로 만들어지므로 ARN은 같습니다.

#### (3) ECR 리포지토리 이름 확인 (`ECR_REPO_PREFIX`)

워크플로는 리포지토리를 만들지 않으므로, ECR에 리포지토리가 **미리 있어야** 합니다 (보통 Terraform으로 생성). 실제 이름을 확인합니다.

```bash
aws ecr describe-repositories --region ap-northeast-2 \
  --query 'repositories[].repositoryName' --output table
```

이 이름은 Terraform `argocd.tf`의 `kustomize.images`(예: `web=<ACCOUNT_ID>.dkr.ecr.ap-northeast-2.amazonaws.com/dev-web`)에 쓰인 주소와 같아야 합니다. Argo CD가 그 주소에서 이미지를 받기 때문에, CI가 다른 리포지토리에 push하면 배포에 반영되지 않습니다.

| ECR 리포지토리 이름                                  | `ECR_REPO_PREFIX` 값        |
| ---------------------------------------------------- | ----------------------------- |
| `dev-web`, `dev-was` (`tf` 저장소의 기본 구성) | `dev-`                      |
| `web`, `was`                                     | 설정하지 않음                 |
| `myproj/web`, `myproj/was`                       | `myproj/` (끝의 `/` 포함) |

#### (4) GitHub에 Secret·Variable 등록

**웹 화면에서 등록**

1. GitHub에서 `kshelp/tf-apps` 저장소 → **Settings**
2. 왼쪽 메뉴 **Secrets and variables** → **Actions**
3. **Secrets** 탭 → **New repository secret**
   - Name: `AWS_ROLE_ARN`
   - Secret: 2단계에서 복사한 역할 ARN (예: `arn:aws:iam::<ACCOUNT_ID>:role/github-actions-tf-apps-ecr`)
   - **Add secret** 클릭
4. **Variables** 탭 → **New repository variable** (필요한 것만)
   - `AWS_REGION`: ECR 리전이 `ap-northeast-2`가 아닐 때만 등록 (예: `us-east-1`)
   - `ECR_REPO_PREFIX`: 3단계에서 접두어가 필요할 때만 등록 (예: `dev-`)

GitHub는 빈 값의 Variable을 만들 수 없습니다. 기본값을 쓰려면 Variable을 **등록하지 않으면** 됩니다.

**gh CLI로 등록**

```bash
gh secret set AWS_ROLE_ARN --repo kshelp/tf-apps \
  --body "arn:aws:iam::<ACCOUNT_ID>:role/github-actions-tf-apps-ecr"

# 필요할 때만
gh variable set AWS_REGION --repo kshelp/tf-apps --body "ap-northeast-2"
gh variable set ECR_REPO_PREFIX --repo kshelp/tf-apps --body "dev-"

# 확인
gh secret list --repo kshelp/tf-apps
gh variable list --repo kshelp/tf-apps
```

#### (5) 동작 확인

1. 저장소 → **Actions** → **Build and Push Images to ECR** → **Run workflow** (브랜치 `main`)
2. `image (web)`, `image (was)` 작업이 모두 성공하는지 확인합니다.
3. ECR에 이미지가 올라갔는지 확인합니다.

   ```bash
   aws ecr describe-images --repository-name dev-was --region ap-northeast-2 \
     --query 'imageDetails[].imageTags' --output text
   ```

자주 나오는 오류

| 오류 메시지                                                      | 원인과 해결                                                                                                                                                                                                                                                                                                                                                                                                |
| ---------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Not authorized to perform sts:AssumeRoleWithWebIdentity`      | 신뢰 정책의 `sub`가 GitHub가 보내는 값과 다릅니다. 이 저장소는 immutable subject 형식(`repo:kshelp@21115109/tf-apps@1476221536:ref:refs/heads/main`)을 쓰므로 이 값이 신뢰 정책에 있어야 합니다. 그 밖에 저장소·브랜치가 다르거나, 1단계 OIDC 공급자가 없습니다. `repo:kshelp/tf-apps:ref:refs/heads/main` 철자와 대소문자를 확인하세요. `main` 이외의 브랜치에서 수동 실행해도 이 오류가 납니다. |
| `Input required and not supplied: role-to-assume`              | `AWS_ROLE_ARN` Secret이 없거나 이름이 다릅니다.                                                                                                                                                                                                                                                                                                                                                          |
| `RepositoryNotFoundException` / `name unknown`               | ECR 리포지토리 이름 또는 `ECR_REPO_PREFIX`가 실제와 다르거나, `AWS_REGION`이 리포지토리가 있는 리전과 다릅니다.                                                                                                                                                                                                                                                                                        |
| push 단계에서 `denied: ... not authorized to perform: ecr:...` | 권한 정책의 `Resource` ARN(리전·계정·리포지토리 이름)이 실제와 다릅니다.                                                                                                                                                                                                                                                                                                                               |
| Terraform `EntityAlreadyExists` (OIDC 공급자)                  | 계정에 GitHub OIDC 공급자가 이미 있습니다. `github_create_oidc_provider = false`로 바꿉니다.                                                                                                                                                                                                                                                                                                                    |
| Argo CD 동기화 오류에 `PodMonitor`가 나옴                      | 클러스터에 Prometheus Operator CRD가 없습니다. 5.7.1의 안내를 참고하세요.                                                                                                                                                                                                                                                                                                                                  |
| 빌드를 건너뛰었다는 경고                                         | 같은 태그가 이미 ECR에 있습니다. `gitops/<app>.yaml`의 태그를 올리세요.                                                                                                                                                                                                                                                                                                                                  |

## 5.7.3 Terraform과 맞물리는 값

- `web.yaml` / `was.yaml`의 `nodePort`(30080 / 30500)는 로드 밸런서 대상 그룹 포트와 같아야 하며, Argo CD Application이 Terraform 변수(`web_node_port` / `was_node_port`)로 덮어씁니다 (`argocd.tf`의 `kustomize.patches`).
- 이미지 이름 `web`, `was`는 Argo CD Application이 ECR 주소로 바꿉니다 (`argocd.tf`의 `kustomize.images`). `ECR_REPO_PREFIX`는 이 ECR 주소와 일치하도록 설정해야 합니다.
- GitHub Actions 역할(`github_actions.tf`)의 push 대상은 인프라 `ecr.tf`가 만드는 리포지토리 이름(`<env>-<app>`)이며, `ECR_REPO_PREFIX` + 앱 이름과 같아야 합니다.
- Argo CD가 이 저장소를 보게 하려면 인프라의 `terraform.tfvars`에 다음 값을 지정합니다.

  ```hcl
  gitops_repo_url      = "https://github.com/kshelp/tf-apps.git"
  gitops_repo_revision = "main"
  gitops_repo_path     = "gitops"
  ```
