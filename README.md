# kde-suspend

KDE Plasma 환경에서 비활성 GUI 앱을 자동으로 SIGSTOP/SIGCONT하는 데몬.

## 기능

- **LID 닫힘**: 모든 비-KDE GUI 프로세스를 SIGSTOP, 열리면 SIGCONT
- **포커스 기반**: 포커스를 잃은 앱을 grace period 후 SIGSTOP, 다시 포커스하면 즉시 SIGCONT
- **미디어 예외**: 오디오 재생 중인 프로세스는 suspend 대상에서 제외
- **프로세스 트리**: 자식 프로세스까지 함께 suspend/resume

## 의존성

| 패키지 | 용도 |
|--------|------|
| `gdbus` (glib2) | LID 이벤트 감지 (logind DBus) |
| `pactl` (libpulse) | 오디오 재생 감지 |
| `systemctl` (systemd) | 서비스 관리 |
| `kdotool` 또는 `xdotool` | 윈도우 PID 추적 |

```bash
# Arch Linux
sudo pacman -S glib2 libpulse xdotool
# kdotool은 AUR: yay -S kdotool (Wayland 권장)
```

## 설치 / 삭제

```bash
make install     # 의존성 확인 → 스크립트 설치 → systemd 서비스 활성화
make uninstall   # 정지된 프로세스 복원 → 서비스 제거 → 파일 삭제
```

## 관리

```bash
make status      # 서비스 상태 + 현재 정지된 PID 목록
make enable      # 서비스 활성화
make disable     # 서비스 비활성화 (프로세스 복원됨)
make resume-all  # 수동으로 모든 정지 프로세스 복원
```

## 설정

systemd service 파일(`~/.config/systemd/user/kde-*.service`)의 `[Service]` 섹션에 환경변수 추가:

```ini
[Service]
Environment=KDE_SUSPEND_GRACE=5     # 포커스 잃은 후 대기 시간 (기본: 3초)
Environment=KDE_SUSPEND_POLL=1      # 폴링 간격 (기본: 2초)
Environment=KDE_SUSPEND_SCAN=60     # 새 윈도우 스캔 간격 (기본: 30초)
```

변경 후 `systemctl --user daemon-reload && systemctl --user restart kde-focus-suspend`.

## 구조

```
kde-suspend/
├── Makefile                          # 설치/삭제 자동화
├── daemons/
│   ├── common.sh                     # 공통 함수
│   ├── lid-suspend.sh                # LID 이벤트 데몬
│   └── focus-suspend.sh              # 포커스 추적 데몬
└── systemd/
    ├── kde-lid-suspend.service       # LID 데몬 서비스
    └── kde-focus-suspend.service     # 포커스 데몬 서비스
```

## 동작 흐름

```
LID 닫힘 → logind DBus 시그널 → lid-suspend.sh → SIGSTOP (비-KDE GUI 전체)
LID 열림 → logind DBus 시그널 → lid-suspend.sh → SIGCONT (복원)

윈도우 포커스 변경 → focus-suspend.sh (polling)
  → 이전 앱: grace period 대기 → 미디어 확인 → SIGSTOP
  → 새 앱: 즉시 SIGCONT
```

## 안전장치

- **Uninstall 시 자동 복원**: 삭제 전 정지된 모든 프로세스를 SIGCONT
- **데몬 종료 시 복원**: SIGTERM/SIGINT 수신 시 모든 프로세스 SIGCONT
- **크래시 복구**: 데몬 재시작 시 이전 state 파일에서 자동 복원
- **KDE 프로세스 보호**: plasmashell, kwin 등 시스템 프로세스는 절대 suspend하지 않음
- **중복 방지**: 이미 정지된 프로세스는 재차 SIGSTOP하지 않음

## 로그 확인

```bash
journalctl --user -t kde-suspend -f
```
