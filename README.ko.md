# VoiceLog

[English](README.md) | **한국어**

맥용 미팅 녹음 · 전사 · 화자분리 앱. 모든 처리가 **이 Mac 안에서만** 일어나며, 음성이 외부로 전송되지 않습니다.

## 할 수 있는 것

| | |
|---|---|
| **녹음** | 마이크와 시스템 오디오(전체 또는 특정 앱 선택)를 분리된 두 트랙으로. **내 마이크+상대 오디오 듀얼 실시간 자막**, **마이크 음소거·무입력 실시간 경고**, **장시간 무음 자동 종료 & 캘린더 일정 종료 리마인드(옵트인)**, **중단된 녹음 크래시 자동 복구**, **반복 회의 이전 맥락 자동 연결**(직전 회의 미완료 할 일 리마인드), 녹음 중 실시간 메모장·**회의 중 실시간 AI 코파일럿**("방금 무슨 얘기 했지?"·"지금까지 핵심 정리"·즉석 질문)·타임스탬프 북마크(`⌘M`), **전역 녹음 단축키**(`⌃⌥R`·`⌃⌥P`·`⌃⌥M`, 권한 불필요)·**플로팅 미니 HUD**(옵트인), 다가오는 캘린더 일정 1클릭 녹음 카드, 화상 회의 자동 감지·알림(옵트인), 메뉴바 퀵 컨트롤·일시정지·마이크 선택·2채널 레벨 미터 |
| **전사** | 엔진 4종 선택. 2단계 용어사전(1:1 치환·유사도 교정), 비파괴 전처리, 스피커폰 에코 제거 |
| **화자** | 자동 분리 + **로컬 화자 음성 프로필**(한 번 기억하면 다음 회의부터 자동 이름 매칭)·**화자별 발화 비중 & 스피치 코칭 인사이트**(비중 %·발화 시간·발언 횟수·말 속도 WPM·습관어·말 겹침·발화 밀도)·병합·발언별 재지정·macOS 캘린더 일정 제목 및 참석자 1클릭 이름 추천(옵트인)·의심 지점 이동 (아래 한계 참조) |
| **가져오기** | **Apple 음성 메모(`⇧⌘I`, iCloud 동기화된 iPhone 녹음 포함)** 미리듣기·원클릭 가져오기, 오디오·영상 파일, 링크(yt-dlp), 감시 폴더 자동 처리 |
| **읽기·편집** | **듀얼 트랙 믹스 미니 플레이어**(`전체`·`내 마이크`·`상대 오디오` 전환, 합산 파형 스크럽, **A-B 구간 반복 재생**, 북마크 핀, **무음 구간 건너뛰기**, 배속 1x~2x, `←/→` 5초 이동), **집중 읽기 모드(`⌃⌘D`)**, **전사문 내 검색(`⌘F`·`⌘G`/`⇧⌘G`) & 화자별 필터**, **편집 실행 취소/다시 실행(`⌥⌘Z`/`⌥⇧⌘Z`)**, **발언별 오디오 클립 저장(`.m4a`) & 앞뒤 구간 트림**(타임스탬프 자동 보정), **핵심 발언 컬러 하이라이트(형광펜)** 필터·모아 복사, 클릭 가능한 AI 챕터 목차, **전체 회의 통합 액션 아이템 대시보드(`⇧⌘T`)** + **Apple 미리 알림 1클릭 전송**, **주간 회의 통계 & AI 주간 리포트(`⇧⌘W`)**, 개인 회의 메모장, 태그·상단 고정 필터, **로컬 자동 분류 규칙**(키워드 → 자동 태그·고정·AI 프롬프트), 다중 선택 일괄 작업(태그·내보내기·`.m4a` 압축·삭제), 문장 수정·분할·병합, 찾아 바꾸기 |
| **내보내기** | **비파괴 개인정보 마스킹·화자 익명화 내보내기**(전화번호·이메일·카드/주민번호·API 키·사용자 지정어), **Slack(`mrkdwn`) 1클릭 복사 · Apple Mail 후속 이메일 초안 열기**, Markdown · 텍스트 · SRT · VTT · FCPXML · HTML · JSON · CSV · PDF · Word, Obsidian 볼트(태그·메모·북마크 포함), **로컬 Markdown 폴더 자동 동기화(옵트인)**, 웹훅 |
| **AI** (옵트인) | **내 메모 확장**(내 메모를 전사문 근거로 보강), **실무 템플릿 10종**(1:1·인터뷰·스프린트 회고·세일즈·기술 설계 등) 자동 추천, AI 챕터 목차, 요약·**AI 주간 업무 리포트**·질의응답·**전체 회의 통합 AI 질문(`⇧⌘K`)**·번역·자동 제목/요약·클릭 가능한 타임스탬프 인용(`[03:12]` 점프). **Apple Intelligence(온디바이스·설정 불필요)**, Ollama·LM Studio, Claude Code CLI, 클라우드 |
| **MCP 서버** | 로컬 stdio MCP v2(`voicelog-mcp`)로 Claude Code·Claude Desktop·Cursor 연동 — 태그·고정·화자·날짜 필터 검색, **액션 아이템 조회·추가·완료 체크**, **하이라이트·북마크** 조회 지원 |
| **macOS 연동** | **Spotlight 검색(`CoreSpotlight`)**, **Apple 단축어(`App Intents`)**(녹음 시작·중지·최근 요약·검색), **사용자 지정 라이브러리 폴더 & iCloud Drive 동기화**, **저장 공간 관리 & 라이브러리 `.zip` 백업/복원**, 단축키 어디서나 받아쓰기(**Cohere Transcribe 2 Nano / 2B 초고속 ANE · 군더더기 제거 모드 지원**) |
| **다국어** | 한국어 · English 완전 지원 (시스템 언어 자동 추종 + 설정에서 즉시 전환) |

녹음·전사·화자분리는 **전부 오프라인**입니다. AI 기능만 예외이고, 로컬 모델을 쓰면 그것도 오프라인입니다. 클라우드를 고르면 전사문이 그 업체로 전송된다고 화면에 경고합니다.

## 핵심 설계: 2트랙 녹음

내 마이크와 시스템 오디오(상대방 음성)를 **분리된 두 파일로** 녹음합니다. 이것이 화자 정확도를 결정하는 설계입니다.

- 내 목소리는 물리적으로 시스템 트랙에 나타날 수 없습니다 → **"나" vs "상대" 구분에 모델이 전혀 필요 없습니다.**
- 화자분리 모델은 *상대방들끼리* 구분하는 더 쉬운 문제만 풀면 됩니다.
- 마이크 트랙에는 화자분리를 돌리지 않습니다. 한 사람뿐인 트랙에 화자분리를 돌리면 한 명을 둘로 쪼개는 오류가 가장 흔하기 때문입니다. (한 공간에 여러 명이면 옵션으로 켤 수 있습니다.)

## 회의 유형

사이드바에서 하나를 고르면 녹음 방식과 화자 분리 방식이 함께 결정됩니다.

| 유형 | 녹음 트랙 | 화자 분리 |
|---|---|---|
| **원격 회의** | 마이크 + 시스템 오디오 | 트랙 분리로 "나" 자동 · 상대는 pyannote |
| **대면 회의** | 마이크만 | 마이크 트랙을 pyannote가 분리 |
| **내 목소리만** | 마이크만 | 없음 (가장 빠름) |

체크박스 세 개(마이크 / 시스템 오디오 / 한 공간에 여러 명) 대신 유형 하나를 고르게 바꿨습니다. 체크박스로는 조합이 8가지인데 그중 3가지만 말이 되고, 잘못 고른 조합이 **오류 없이 조용히 틀리기** 때문입니다 — 대면 회의를 원격 설정으로 녹음하면 모든 발화가 "나"로 귀속됩니다.

### 대면 회의의 한계

**"나"를 자동으로 알 수 없습니다.** 원격 회의에서는 트랙이 물리적으로 분리되어 "나 vs 상대"가 공짜지만, 한 공간에서는 어느 목소리가 Mac을 든 사람인지 앱이 알 방법이 없습니다. 전사가 끝나면 **화자 이름을 눌러 직접 바꾸세요** — 본인을 "나"로 지정하면 됩니다. 이름은 `meta.json`의 `speakers[].displayName`만 바뀌고 전사 내용은 그대로입니다.

**정확도도 떨어집니다.** 노트북 마이크 하나에 여러 명이 원거리로 들어오면 말겹침과 거리별 음량 차 때문에, 각자 마이크로 깨끗이 녹음된 원격 회의 믹스보다 어렵습니다. 얼마나 떨어지는지는 아래 [화자 분리의 실제 한계](#화자-분리의-실제-한계)에 실측으로 적었습니다.

## 기술 선택

| 영역 | 선택 | 이유 |
|---|---|---|
| 전사 | Whisper large-v3 · Apple `SpeechAnalyzer` · Parakeet v3 · TinyASR — 설정에서 선택 | 아래 참조 |
| 화자분리 | [FluidAudio](https://github.com/FluidInference/FluidAudio) 오프라인 파이프라인 | pyannote 세그멘테이션 + WeSpeaker 임베딩 + VBx 클러스터링, Neural Engine 실행 |
| 시스템 오디오 | CoreAudio Process Tap (`AudioHardwareCreateProcessTap`) | 화면 기록 권한 없이 자체 오디오만 제외하고 캡처, 블루투스 HFP 전환 대응 |
| 마이크 | AVAudioEngine | 입력 장치 선택 및 별도 트랙 확보 |

전사와 화자분리는 **녹음이 끝난 뒤** 전체 파일에 대해 실행합니다. 실시간 슬라이딩 윈도우보다 화자 분리 품질이 뚜렷하게 좋습니다.

### 전사 엔진 네 가지

어느 쪽이 나은지는 회의마다 다르므로 선택은 사용자 몫입니다. 사이드바에서 바꿀 수 있고, 각 녹음은 어떤 엔진으로 전사됐는지 `meta.json`에 기록합니다.

| | Whisper large-v3 (기본) | Apple `SpeechAnalyzer` | Parakeet v3 | TinyASR |
|---|---|---|---|---|
| 구현 | [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) Core ML | macOS 26 내장 | [FluidAudio](https://github.com/FluidInference/FluidAudio) Core ML | [TinyASR](https://github.com/dkaraush/tinyasr) Rust 헬퍼 (GPL-3.0) |
| 속도 | 실시간의 약 9배 | 실시간의 약 143배 | 매우 빠름 | 실시간의 약 75–80배 (4스레드) |
| 추가 다운로드 | 약 630MB | 거의 없음 | 중간 | 언어 팩당 약 30–37 MiB |
| 강점 | **한국어 정확도**, 한영 혼용 | 즉시 시작, 가벼움 | 긴 회의 처리 속도 | 작고 빠름, 용어 인식, 75개 언어 |
| 한국어 | ✅ | ✅ | ❌ **지원 안 함** | ✅ |

Parakeet은 유럽 언어 전용입니다. 한국어·일본어·중국어는 해당 문자의 토큰이 없어 음차해 버립니다 — `안녕하세요 반갑습니다` → `AnjongaSayoPangapsNida`. 한국어 회의라면 Whisper·Apple·TinyASR 중에서 고르면 됩니다.

TinyASR은 선택형 경량 엔진입니다. FLEURS 한국어 시험 세트(382문장) CER 5.27%였고, 실제 회의 발췌에서는 `GitHub`, `CLI`, `PR` 같은 용어를 Apple보다 잘 유지했습니다. TinyASR 라이브러리와 모델 파일은 **GPL-3.0-or-later**이므로 빌드·배포 시 해당 라이선스를 따라야 합니다. 헬퍼 바이너리는 `Tools/TinyASRRunner`에서 `Scripts/build-tinyasr-helper.sh`로 빌드합니다(Rust 필요).

기본값이 Whisper인 것은 측정 결과입니다. **실제 63.7분 한국어 스프린트 회의**(7명)를 60초씩 5구간 발췌해, 문맥상 정답이 확정되는 도메인 용어 29개로 채점했습니다:

| | 맞은 용어 | 실시간 배속 |
|---|---|---|
| Whisper large-v3 | **23 / 29 (79%)** | 9배 |
| Apple | 14 / 29 (48%) | 143배 |

Apple은 `GitHub`→`기톱`, `클로드`→`클론`, `개선사항`→`개선상`, `DB 스키마`→`TV 스키마`로 냈고 `백엔드`는 나올 때마다 `백앤드`였습니다.

**한영 혼용이 Whisper의 가장 뚜렷한 우위입니다.** 예전 이 문서는 그걸 "검증하지 못했다"고 적어 두었습니다 — 한국어 TTS가 영어 단어를 철자로 읽어 합성 오디오에 코드스위칭이 담기지 않았기 때문입니다. 사람 목소리로 확인됐습니다. 화자가 "What can be improved"와 "PR"이라고 말한 자리에서 Whisper는 둘 다 그대로 썼고, Apple은 `왓캔비 인프로브도`와 `피아을`로 썼습니다.

Apple이 일방적으로 뒤지지는 않습니다. 한 사람이 끊김 없이 말한 발췌에서는 Apple이 이겼고, 이 비교에서 **의미가 뒤집힌 유일한 오류**를 Whisper가 냈습니다 — `부스트업 하는 걸로 했거든요`가 `부스팅업 하는 것도 모르거든요`로 돌아왔습니다.

> **Whisper는 모든 녹음에서 결정적이지 않습니다.** 감탄사나 말더듬이 반복되면 반복 판정 임계값에 걸려 온도를 올려 재시도하는데, 그때부터 샘플링이 확률적이 됩니다. 그런 구간이 있는 60초 발췌를 세 번 돌려 세 가지 결과가 나왔습니다. 「다시 처리」를 눌러도 전사문이 조금 달라질 수 있다는 뜻입니다.

Whisper 쪽은 흔히 쓰이는 `mlx-whisper` 파이썬 구성과 **같은 모델 계열**이지만, 파이썬 런타임·`ffmpeg`·Hugging Face 토큰 없이 서명된 `.app` 안에서 돕니다. 화자분리도 pyannote를 Core ML로 변환한 것이므로, 결과적으로 파이썬 파이프라인과 동일한 모델을 네이티브로 쓰는 셈입니다.

네 엔진 모두 **단어 단위 타임스탬프**를 사용합니다. Whisper는 기본이 구간 단위이지만 `wordTimestamps`를 켜서 화자 배정 정밀도를 유지합니다 — 한 구간이 화자 전환을 걸치는 일이 흔하기 때문입니다. Parakeet은 토큰 타임스탬프가 없으면 전사를 아예 버립니다. 시각 없는 단어는 화자에게 배정할 수 없고, 배정된 텍스트가 이 앱의 산출물 전부이기 때문입니다.

### 화자 분리의 실제 한계

전사보다 화자 분리가 약합니다. 실제 회의로 측정한 것을 그대로 적습니다 — 처음 쓸 때 당황하지 않으시라고요.

**참석자 수를 꼭 넣으세요.** 자동에 두면 63.7분 7인 회의가 **한 명**으로 나왔습니다. 세그멘테이션은 458개 구간을 제대로 잘라냈는데 클러스터링이 전부 한 사람에게 몰아준 것입니다. 사이드바의 **참석자 수**를 지정하면 그 수대로 갈립니다. 자동 판정이 한 명으로 나오면 전사문 위에 그렇다고 알려주고, 거기서 바로 수를 지정해 다시 처리할 수 있습니다.

**다만 참석자 수는 "강제"입니다.** 지정한 수를 반드시 만들어 냅니다. 이 회의에서 화자분리가 실제로 구분해 내는 목소리는 여섯이었고, 일곱을 요구하자 **가장 많이 말한 사람을 둘로 쪼갰습니다.** 말수 적은 참석자가 살아나는 게 아닙니다. 그래서 화자 병합이 필요합니다.

**시간당 30곳쯤은 손으로 고쳐야 합니다.** 문장 한가운데서 화자가 바뀌는 지점이 그만큼 나옵니다. 설정으로는 줄지 않습니다 — 참석자 수(5·7·9), 최소 구간 길이(0.5~3.0초), 라이브러리 버전을 바꿔 가며 재도 27~36건에서 움직이지 않았습니다.

그래서 고치는 도구를 갖췄습니다:

| 도구 | 하는 일 |
|---|---|
| **참석자 수** | 화자 수를 고정 |
| **화자 병합** | 잘못 쪼개진 두 화자를 하나로 (화자 이름 우클릭) |
| **발언별 화자 지정** | 발언 하나를 다른 참석자에게 (발언 우클릭) |
| **의심 전환 이동** | 문장이 잘린 자리로 바로 스크롤 — 눈으로 찾지 않아도 됨 |
| **다시 처리** | 설정을 바꿔 보관된 오디오로 재실행 |

## 요구 사항

- macOS 26 이상 (`SpeechAnalyzer` 요구사항)
- Apple Silicon 권장 (모델이 Neural Engine에서 실행)
- 첫 실행 시 음성 모델과 화자분리 모델(~100 MB)을 자동으로 내려받습니다

## 설치

[GitHub Releases](https://github.com/sunhyung/VoiceLog/releases)에서 최신 `.dmg`(또는 `.zip`)를 내려받아 **VoiceLog.app**을 `/Applications` 폴더로 복사하세요.

> **처음 실행할 때 ("확인되지 않은 개발자" 경고 해결):** Apple Developer ID 인증서 없이 애드혹 서명으로 배포되므로, macOS Gatekeeper가 첫 실행을 막을 수 있습니다. 터미널에서 아래 명령어를 한 번만 실행하면 바로 열립니다:
>
> ```bash
> xattr -cr /Applications/VoiceLog.app
> open /Applications/VoiceLog.app
> ```
>
> 또는 **시스템 설정 › 개인정보 보호 및 보안 › 확인 없이 열기**에서도 허용할 수 있습니다.

## 빌드 및 실행

```bash
# 빌드 후 바로 실행
./Scripts/build-app.sh release
open .build/out/Products/Release/VoiceLog.app

# 또는 /Applications/VoiceLog.app 으로 바로 설치
./Scripts/build-app.sh release --install
open /Applications/VoiceLog.app
```

빌드 스크립트는 `VoiceLog`와 로컬 MCP 서버(`voicelog-mcp`)를 함께 빌드하고, Rust(`cargo`)가 있으면 TinyASR 헬퍼도 빌드해 `.app` 번들 안에 묶고 서명합니다.

`.app` 번들로 감싸는 이유: macOS는 마이크·시스템 오디오 녹음 권한을 **서명된 번들 아이덴티티**에 붙이고 `Info.plist`의 사용 설명 문구를 읽습니다. SwiftPM이 만든 맨 실행 파일은 권한을 받을 수 없습니다.

> `Scripts/create-signing-identity.sh`로 로컬 자체 서명 인증서(`VoiceLog Local Signing`)를 한 번 만들어 두면 재빌드해도 권한을 다시 묻지 않습니다. 인증서가 없으면 애드혹(ad-hoc) 서명으로 폴백합니다.

### 릴리즈 (GitHub Actions 자동화)

버전 태그(`v*`)를 푸시하면 `macos-26` 러너에서 자동으로 `swift test`를 통과한 뒤 `VoiceLog.app`(`voicelog-mcp` 포함)을 빌드·서명하고 `.dmg` · `.zip` · `.sha256` 파일을 묶어 GitHub Release를 생성합니다:

```bash
git tag v1.0.0
git push origin v1.0.0
```

- 하이픈이 포함된 태그(예: `v1.0.0-beta.1`)는 자동으로 프리릴리즈로 등록됩니다.
- 별도 시크릿이 없으면 애드혹 서명으로 바로 배포됩니다. Developer ID 서명 및 공증(Notarization)까지 자동화하려면 저장소 Secrets에 `DEVELOPER_ID_CERTIFICATE_P12`, `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `DEVELOPER_ID_IDENTITY` 및 선택적으로 `APPLE_ID`, `APPLE_APP_PASSWORD`, `APPLE_TEAM_ID`를 등록하세요.

### 필요한 권한

| 권한 | 용도 | 시점 |
|---|---|---|
| 마이크 | 내 목소리 녹음 | 첫 녹음 시 프롬프트 |
| 시스템 오디오 녹음 | 상대방 회의 음성 캡처 (CoreAudio Process Tap) | 첫 녹음 시 프롬프트 |

화면 픽셀은 읽지 않으며, **시스템 오디오 녹음 전용 권한**(`NSAudioCaptureUsageDescription`)만 사용합니다.

## 로컬 MCP 서버 (`voicelog-mcp`)

VoiceLog는 저장된 녹음·전사문·AI 노트를 외부 AI 앱에서 바로 검색하고 읽을 수 있도록 **읽기 전용 로컬 stdio MCP 서버**(`voicelog-mcp`)를 앱 번들에 함께 포함합니다(`VoiceLog.app/Contents/Helpers/voicelog-mcp`).

- **프라이버시**: 네트워크 포트를 열지 않고 로컬 stdin/stdout(JSON-RPC 2.0)으로만 통신하며, 쓰기·삭제 없이 읽기 전용으로 동작합니다. (연동한 AI 앱이 읽어간 내용을 자체 모델로 보낼 수 있으므로 연동 여부는 사용자가 직접 설정합니다.)
- 앱 내 **`⌘, → 자동화`** 탭에서 현재 설치 경로에 맞는 Claude Code 명령어와 MCP JSON을 한 번에 복사할 수 있습니다.

### Claude Code에 등록

```bash
claude mcp add voicelog -- "/Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp"
```

### Claude Desktop / Cursor 설정 (`mcpServers`)

```json
{
  "mcpServers": {
    "voicelog": {
      "command": "/Applications/VoiceLog.app/Contents/Helpers/voicelog-mcp"
    }
  }
}
```

> 기본으로 `~/Library/Application Support/VoiceLog`를 읽습니다. 다른 저장소를 지정하려면 `"args": ["--store", "/path/to/VoiceLog"]`를 추가하세요.

### 제공 툴 (읽기 전용 6종)

| 툴 | 설명 |
|---|---|
| `list_recordings` | 저장된 녹음 목록 조회 (최신순, 키워드·태그·고정 필터 및 개수 제한 지원) |
| `search_recordings` | 전체 회의 제목·태그·화자·전사문·AI 노트 통합 검색 및 일치 발췌 반환 |
| `get_recording` | 녹음 1건의 메타데이터, 태그·고정 여부, 참석자, 저장된 AI 노트, 번역 목록, 오디오 파일 경로 조회 |
| `get_transcript` | 전사문 전체 조회 (`markdown`, `text`, `json`, `srt`, `vtt`, `csv` 및 저장된 번역본 지정 가능) |
| `get_notes` | 해당 녹음에 저장된 모든 AI 요약·질의응답 노트 조회 |
| `get_recent_summary` | 최근 N개 회의의 제목·날짜·참석자·최신 요약(또는 도입부) 다이제스트 조회 |

## 개발

```bash
swift build          # 라이브러리 + 앱 + CLI/MCP 빌드
swift test           # 503개 단위 테스트
```

### voicelog-eval — 자기 녹음으로 직접 재보기

이 문서의 수치는 전부 이 도구로 냈습니다. 같은 오디오에 전사 엔진들을 돌려 결과를 나란히 출력하고, 화자분리는 한 번만 실행해 공유하므로 차이는 순수하게 전사 품질에서 옵니다.

```bash
swift run voicelog-eval <오디오> ko-KR                    # 모든 엔진 비교
swift run voicelog-eval <오디오> ko-KR --engine apple     # 하나만
swift run voicelog-eval --url "https://..." ko-KR         # 링크에서 받아 처리 (yt-dlp 필요)
swift run voicelog-eval <오디오> ko-KR --speakers 7 --attribution
```

입력은 16 kHz mono WAV뿐 아니라 mp3·m4a·mp4·mov 등 macOS가 디코딩할 수 있는 것이면 됩니다.

`--attribution`은 전사문 대신 **화자 배정 리포트**를 냅니다 — 문장을 자르고 지나간 화자 전환을 세고 그 자리를 보여줍니다. 위의 "시간당 30곳"이 이 숫자이고, 라이브러리를 올린 뒤 실제로 좋아졌는지 확인하는 것도 이걸로 합니다.

화자분리 손잡이(`--speakers`, `--min-seg`, `--diar-threshold` 등)는 `swift run voicelog-eval` 을 인자 없이 실행하면 각각의 **실측 결과와 함께** 나옵니다. 어느 것이 듣고 어느 것이 안 듣는지 적어 두었습니다.

## 저장 구조

녹음 1건 = 폴더 1개. 복사·백업·삭제를 통째로 할 수 있고, `meta.json`은 자기 폴더 밖을 가리키지 않습니다.

```
~/Library/Application Support/VoiceLog/Recordings/<uuid>/
├── meta.json     전사 · 화자 · 메타데이터
├── mic.wav       내 마이크 트랙
└── system.wav    시스템 오디오 트랙
```

WAV 트랙은 **16 kHz · mono · 16-bit**입니다. Apple 음성 모델과 화자분리 모델의 네이티브 입력 레이트와 일치해 재샘플링 손실이 없고, 1시간 2트랙이 약 230 MB입니다. `⌘, → 녹음·전사`에서 **전사 완료 후 오디오 자동 압축(.m4a)**을 켜면 전사 후 32 kbps AAC(`.m4a`, 약 28 MB/시간)로 자동 변환되어 저장 공간을 약 88% 줄일 수 있습니다.

`meta.json`의 날짜 필드는 `createdAt` 하나이며 ISO 8601 UTC입니다. 아래는 필수 필드만 보인 것이고, 기능을 쓰면 선택 필드가 더 붙습니다 — `importedFilename`(가져온 파일), `isPinned`·`tags`(상단 고정·태그), `notes`(AI 노트), `translations`(번역), `emptyTranscriptReason`·`speakerSeparationNote`(전사·화자분리가 왜 비었거나 미심쩍은지). 전부 선택 사항이라 **그 기능이 생기기 전에 저장된 녹음도 그대로 읽힙니다.**

```json
{
  "id": "00000000-0000-0000-0000-000000000000",
  "title": "주간 회의",
  "createdAt": "2026-07-21T13:00:00Z",
  "duration": 1812.5,
  "localeIdentifier": "ko-KR",
  "transcriptionEngine": "whisperLargeV3",
  "microphoneTrackFilename": "mic.wav",
  "systemTrackFilename": "system.wav",
  "speakers": [
    { "id": "me", "displayName": "나", "track": "microphone", "colorIndex": 0 }
  ],
  "segments": [
    {
      "id": "11111111-1111-1111-1111-111111111111",
      "track": "system",
      "speakerID": "system-1",
      "range": { "start": 12.5, "end": 15.2 },
      "text": "안녕하세요",
      "isFinal": true
    }
  ]
}
```

## 구조

```
Sources/VoiceLogCore/
├── Audio/          캡처(Process Tap/AVAudioEngine), 에코 감지·마스킹, 전처리, AAC 압축
├── Transcription/  전사 엔진 4종 → 단어별 타임스탬프, 2단계 사용자 사전 후처리
├── Diarization/    FluidAudio 화자 스팬 + 단어↔화자 병합
├── Pipeline/       처리 오케스트레이션, 에코 필터, 시간순 결합, 전사문 진단·화자 배정 점검
├── Import/         파일·링크(yt-dlp) 가져오기, 감시 폴더
├── Intelligence/   LLM 요약·질의응답·번역·자동 제목·타임스탬프 인용 (로컬·CLI·클라우드, 옵트인)
├── Localization/   한국어·영어 다국어화 (`L10n`, `AppLanguage`)
├── MCP/            로컬 읽기 전용 MCP JSON-RPC 2.0 서버
├── Store/          JSON 영속화, 내보내기 10종(FCPXML 포함), Obsidian·웹훅 연동, 검색·치환
├── Playback/       재생 위치와 전사문 동기화
├── Dictation/      전역 받아쓰기
└── Models/         값 타입

Sources/VoiceLogApp/   SwiftUI 화면 (메인 창, 메뉴바 퀵 컨트롤, 설정)
Sources/VoiceLogMCP/   로컬 MCP stdio 실행 파일 (`voicelog-mcp`)
Sources/VoiceLogEval/  측정 도구 (위 "voicelog-eval" 참조)
```

### 두 트랙의 시각을 맞추는 방법

시스템 오디오 프로세스 탭과 `AVAudioEngine`은 시작 시점이 미세하게 다르고, 블루투스 HFP 전환 등으로 탭이 재연결될 때 짧은 공백이 생길 수 있습니다. 두 트랙이 어긋나면 화자분리 시각·에코 감지·전사 시각을 비교할 수 없게 됩니다.

그래서 `TrackWriter`가 **첫 버퍼의 오프셋과 중간 재연결 갭(>250 ms)만큼 무음으로 채웁니다.** 그 결과 모든 트랙에서 *파일 시각 == 세션 시각*이 성립하고, 두 파이프라인의 결과를 직접 비교할 수 있습니다.

### 실패해도 녹음은 남습니다

녹음을 멈추면 전사·화자분리를 **시작하기 전에** 먼저 저장합니다. 후처리는 실패할 수 있지만 대체 불가능한 것은 녹음 자체이기 때문입니다. 전사가 실패해도 오디오와 메타데이터는 그대로 남고, 목록에 "전사 없음"으로 표시됩니다.
