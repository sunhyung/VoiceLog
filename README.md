# VoiceLog

맥용 미팅 녹음 · 전사 · 화자분리 앱. 모든 처리가 **이 Mac 안에서만** 일어나며, 음성이 외부로 전송되지 않습니다.

## 핵심 설계: 2트랙 녹음

내 마이크와 시스템 오디오(상대방 음성)를 **분리된 두 파일로** 녹음합니다. 이것이 화자 정확도를 결정하는 설계입니다.

- 내 목소리는 물리적으로 시스템 트랙에 나타날 수 없습니다 → **"나" vs "상대" 구분에 모델이 전혀 필요 없습니다.**
- 화자분리 모델은 *상대방들끼리* 구분하는 더 쉬운 문제만 풀면 됩니다.
- 마이크 트랙에는 화자분리를 돌리지 않습니다. 한 사람뿐인 트랙에 화자분리를 돌리면 한 명을 둘로 쪼개는 오류가 가장 흔하기 때문입니다. (한 공간에 여러 명이면 옵션으로 켤 수 있습니다.)

## 기술 선택

| 영역 | 선택 | 이유 |
|---|---|---|
| 전사 | Apple `SpeechAnalyzer` **또는** Whisper large-v3 — 설정에서 선택 | 아래 참조 |
| 화자분리 | [FluidAudio](https://github.com/FluidInference/FluidAudio) 오프라인 파이프라인 | pyannote 세그멘테이션 + WeSpeaker 임베딩 + VBx 클러스터링, Neural Engine 실행 |
| 시스템 오디오 | ScreenCaptureKit | `excludesCurrentProcessAudio`로 자기 소리 되먹임을 원천 차단 |
| 마이크 | AVAudioEngine | 별도 트랙 확보 |

전사와 화자분리는 **녹음이 끝난 뒤** 전체 파일에 대해 실행합니다. 실시간 슬라이딩 윈도우보다 화자 분리 품질이 뚜렷하게 좋습니다.

### 전사 엔진 두 가지

어느 쪽이 나은지는 회의마다 다르므로 선택은 사용자 몫입니다. 사이드바에서 바꿀 수 있고, 각 녹음은 어떤 엔진으로 전사됐는지 `meta.json`에 기록합니다.

| | Whisper large-v3 (기본) | Apple `SpeechAnalyzer` |
|---|---|---|
| 구현 | [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) Core ML | macOS 26 내장 |
| 속도 | 실시간의 약 8배 | 실시간의 약 100배 |
| 추가 다운로드 | 약 630MB | 거의 없음 |
| 강점 | **한국어 정확도** | 즉시 시작, 가벼움 |

기본값이 Whisper인 것은 측정 결과입니다. 33초 합성 3인 회의에서:

| | 정확히 맞은 발화 | 인식 단어 | 전사 시간 |
|---|---|---|---|
| Whisper large-v3 | **5 / 7** | 47 | 4.0초 |
| Apple | 2 / 7 | 32 | 0.3초 |

Apple은 한 발화를 **통째로 누락**했고 다른 하나는 `"빠 입니다."` 로 뭉개졌습니다. Whisper가 틀린 것은 `색인`→`세긴`, `쿼리`→`거리` 두 단어뿐이었습니다.

> 합성 음성 33초 한 개 기준입니다. 실제 회의는 잡음·말겹침·억양이 있어 다를 수 있습니다. 한영 혼용 정확도는 **검증하지 못했습니다** — 한국어 TTS가 영어 단어를 철자로 읽어버려 테스트 오디오에 실제 코드스위칭이 담기지 않았습니다. 아래 `voicelog-eval`로 본인 녹음에서 직접 확인해 보세요.

Whisper 쪽은 흔히 쓰이는 `mlx-whisper` 파이썬 구성과 **같은 모델 계열**이지만, 파이썬 런타임·`ffmpeg`·Hugging Face 토큰 없이 서명된 `.app` 안에서 돕니다. 화자분리도 pyannote를 Core ML로 변환한 것이므로, 결과적으로 파이썬 파이프라인과 동일한 모델을 네이티브로 쓰는 셈입니다.

두 엔진 모두 **단어 단위 타임스탬프**를 사용합니다. Whisper는 기본이 구간 단위이지만 `wordTimestamps`를 켜서 화자 배정 정밀도를 유지합니다 — 한 구간이 화자 전환을 걸치는 일이 흔하기 때문입니다.

## 요구 사항

- macOS 26 이상 (`SpeechAnalyzer` 요구사항)
- Apple Silicon 권장 (모델이 Neural Engine에서 실행)
- 첫 실행 시 음성 모델과 화자분리 모델(~100 MB)을 자동으로 내려받습니다

## 빌드 및 실행

```bash
./Scripts/build-app.sh release
open .build/arm64-apple-macosx/release/VoiceLog.app
```

`.app` 번들로 감싸는 이유: macOS는 마이크·화면 기록 권한을 **서명된 번들 아이덴티티**에 붙이고 `Info.plist`의 사용 설명 문구를 읽습니다. SwiftPM이 만든 맨 실행 파일은 권한을 받을 수 없습니다.

> 스크립트는 애드혹(ad-hoc) 서명을 사용합니다. 바이너리가 바뀌면 서명 아이덴티티도 바뀌므로 **재빌드할 때마다 권한을 다시 물어봅니다.** 권한을 고정하려면 Developer ID로 서명하세요.

### 필요한 권한

| 권한 | 용도 | 시점 |
|---|---|---|
| 마이크 | 내 목소리 녹음 | 첫 녹음 시 프롬프트 |
| 화면 기록 | 시스템 오디오 캡처 (ScreenCaptureKit) | 첫 녹음 시 프롬프트 |

화면 기록 권한은 오디오 캡처에만 쓰입니다. 앱은 화면 출력(`.screen`)을 등록하지 않으므로 **화면 픽셀을 읽지 않습니다.**

## 개발

```bash
swift build          # 라이브러리 + 앱 빌드
swift test           # 42개 단위 테스트
```

### 두 엔진 비교하기

같은 오디오에 두 전사 엔진을 모두 돌려 결과를 나란히 출력합니다. 화자분리는 한 번만 실행해 공유하므로, 차이는 순수하게 전사 품질에서 옵니다.

```bash
swift run voicelog-eval ~/Library/Application\ Support/VoiceLog/Recordings/<uuid>/system.wav ko-KR
```

입력은 16 kHz mono WAV면 무엇이든 됩니다. 어느 엔진을 쓸지 고르기 전에 자기 회의 녹음으로 직접 확인해 보는 용도입니다.

## 저장 구조

녹음 1건 = 폴더 1개. 복사·백업·삭제를 통째로 할 수 있고, `meta.json`은 자기 폴더 밖을 가리키지 않습니다.

```
~/Library/Application Support/VoiceLog/Recordings/<uuid>/
├── meta.json     전사 · 화자 · 메타데이터
├── mic.wav       내 마이크 트랙
└── system.wav    시스템 오디오 트랙
```

WAV 트랙은 **16 kHz · mono · 16-bit**입니다. Apple 음성 모델과 화자분리 모델의 네이티브 입력 레이트와 일치해 재샘플링 손실이 없고, 1시간 2트랙이 약 230 MB입니다.

`meta.json`의 날짜 필드는 `createdAt` 하나이며 ISO 8601 UTC입니다:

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
├── Audio/          캡처와 16 kHz WAV 기록 (두 트랙의 시각을 세션 시각에 맞춤)
├── Transcription/  Apple 온디바이스 전사 → 단어별 타임스탬프
├── Diarization/    FluidAudio 화자 스팬 + 단어↔화자 병합
├── Pipeline/       트랙별 처리 오케스트레이션과 시간순 결합
├── Store/          JSON 영속화, Markdown 내보내기
└── Models/         값 타입

Sources/VoiceLogApp/   SwiftUI 화면
```

### 두 트랙의 시각을 맞추는 방법

ScreenCaptureKit은 `AVAudioEngine`보다 늦게 시작합니다. 두 트랙이 어긋나면 화자분리 시각(시스템 트랙 파일 기준)과 전사 시각(마이크 트랙 기준)을 비교할 수 없게 됩니다.

그래서 `TrackWriter`가 **첫 버퍼의 오프셋만큼 파일 앞을 무음으로 채웁니다.** 그 결과 모든 트랙에서 *파일 시각 == 세션 시각*이 성립하고, 두 파이프라인의 결과를 직접 비교할 수 있습니다.

### 실패해도 녹음은 남습니다

녹음을 멈추면 전사·화자분리를 **시작하기 전에** 먼저 저장합니다. 후처리는 실패할 수 있지만 대체 불가능한 것은 녹음 자체이기 때문입니다. 전사가 실패해도 오디오와 메타데이터는 그대로 남고, 목록에 "전사 없음"으로 표시됩니다.
