# kde-suspend

KDE Plasma 환경에서 비활성 GUI 앱을 자동으로 SIGSTOP/SIGCONT하고,
전원 상태에 따라 시스템 suspend를 트리거하는 데몬 모음.

## 기능

- **LID 닫힘**: 모든 비-KDE GUI 프로세스를 SIGSTOP, 열리면 SIGCONT
- **포커스 기반**: 포커스를 잃은 앱을 grace period 후 SIGSTOP, 다시 포커스하면 즉시 SIGCONT
- **전원 연동 suspend**: AC 언플러그 + LID 닫힘 → `systemctl suspend` 자동 호출
- **네트워크 상태 관리**: sleep 직전 WiFi/BT 끄기, resume 시 이전 상태 복구
- **터치/스타일러스 복구**: sleep hook으로 THC/QuickSPI 모듈 재로드 + iptsd 재시작
- **미디어 예외**: 오디오 재생 중인 프로세스는 suspend 대상에서 제외
- **프로세스 트리**: 자식 프로세스까지 함께 suspend/resume

## 구조

```
kde-suspend/
├── Makefile
├── daemons/                            # 사용자 레벨 데몬 (systemd user service)
│   ├── common.sh                       # 공통 함수 (WiFi/BT 헬퍼 포함)
│   ├── lid-suspend.sh                  # LID 이벤트 → GUI 프로세스 SIGSTOP
│   ├── focus-suspend.sh                # 포커스 추적 → SIGSTOP
│   └── power-suspend.sh                # AC 언플러그 + LID 닫힘 → suspend
├── hooks/                              # 시스템 레벨 sleep hook (sudo 설치)
│   ├── suspend_and_hibernate_fix.sh    # THC/QuickSPI/SAM 모듈 제거·복구 + iptsd
│   └── kde-suspend-network.sh          # WiFi/BT 상태 저장·끄기·복구
└── systemd/                            # user service 정의
    ├── kde-lid-suspend.service
    ├── kde-focus-suspend.service
    └── kde-power-suspend.service
```

## 의존성

| 패키지 | 용도 | 필수 여부 |
|--------|------|-----------|
| `gdbus` (glib2) | LID/AC 이벤트 감지 (logind DBus) | 필수 |
| `pactl` (libpulse) | 오디오 재생 감지 | 필수 |
| `systemctl`, `udevadm` (systemd) | 서비스 관리, 디바이스 정착 대기 | 필수 |
| `nmcli` (NetworkManager) 또는 `rfkill` | WiFi 제어 (sleep hook) | 필수 |
| `bluetoothctl` (bluez) 또는 `rfkill` | Bluetooth 제어 (sleep hook) | 필수 |
| `iptsd-systemd` (iptsd) | 터치/스타일러스 데몬 제어 | 필수 |
| `kdotool` | 활성 윈도우 PID 추적 (KDE Wayland) | **focus-suspend 필수** |
| `xdotool` | 활성 윈도우 PID 추적 (X11/XWayland) | focus-suspend 대안 |

> **주의**: `kdotool`/`xdotool` 없이는 `focus-suspend` 데몬이 동작하지 않습니다.
> KDE Wayland 환경에서는 `kdotool`(AUR)을 권장합니다.
> `lid-suspend`와 `power-suspend`는 이 의존성 없이도 정상 동작합니다.

```bash
# Arch Linux / Manjaro — 필수 패키지
sudo pacman -S glib2 libpulse networkmanager bluez-utils

# focus-suspend 사용 시 (KDE Wayland 권장)
yay -S kdotool

# focus-suspend 사용 시 (X11/XWayland 환경)
sudo pacman -S xdotool
```

## 설치

```bash
# 1. 사용자 레벨 데몬 (sudo 불필요)
make install

# 2. 시스템 sleep hook (sudo 필요)
sudo make install-hooks
```

## 삭제

```bash
make uninstall
sudo make uninstall-hooks
```

## 관리

```bash
make status      # 서비스 상태 + 정지된 PID / 네트워크 상태
make enable      # 사용자 서비스 활성화
make disable     # 사용자 서비스 비활성화
make resume-all  # 수동으로 모든 정지 프로세스 복원
```

## 설정

`~/.config/systemd/user/kde-*.service`의 `[Service]` 섹션에 환경변수 추가:

```ini
[Service]
Environment=KDE_SUSPEND_GRACE=5      # 포커스 잃은 후 대기 시간 (기본: 3초)
Environment=KDE_SUSPEND_POLL=1       # 폴링 간격 (기본: 2초)
Environment=KDE_SUSPEND_SCAN=60      # 새 윈도우 스캔 간격 (기본: 30초)
Environment=KDE_SUSPEND_AC_GRACE=10  # AC 언플러그 후 suspend 대기 시간 (기본: 10초)
```

변경 후: `systemctl --user daemon-reload && systemctl --user restart <서비스명>`

## 동작 흐름

```
AC 언플러그 → power-suspend.sh (sysfs polling)
  → 10초 grace period → LID 닫힘 확인 → systemctl suspend
LID 닫힘 (배터리 상태) → power-suspend.sh → systemctl suspend

LID 닫힘 → lid-suspend.sh → SIGSTOP (비-KDE GUI 전체)
LID 열림  → lid-suspend.sh → SIGCONT (복원)

윈도우 포커스 변경 → focus-suspend.sh (polling)
  → 이전 앱: grace period → SIGSTOP / 새 앱: 즉시 SIGCONT

suspend 직전 → /usr/lib/systemd/system-sleep/ hooks (root, 병렬 실행)
  suspend_and_hibernate_fix.sh pre:
    iptsd stop → modprobe -r surface_serial_hub → intel_quickspi → intel_thc
  kde-suspend-network.sh pre:
    WiFi/BT 상태 저장 → WiFi off → BT off

resume 직후 → hooks post
  suspend_and_hibernate_fix.sh post:
    modprobe intel_thc → intel_quickspi → surface_serial_hub
    → udevadm settle → iptsd start
  kde-suspend-network.sh post:
    WiFi/BT 이전 상태로 복구
```

## 안전장치

- **Uninstall 시 자동 복원**: 정지된 모든 프로세스를 SIGCONT
- **데몬 종료 시 복원**: SIGTERM/SIGINT 수신 시 모든 프로세스 SIGCONT
- **AC grace period**: 충전기를 뽑았다가 바로 다시 꽂으면 suspend 취소
- **KDE 프로세스 보호**: plasmashell, kwin 등은 절대 SIGSTOP하지 않음
- **udevadm settle**: iptsd 재시작 전 디바이스 초기화 완료를 보장 (터치 지연 최소화)

## 로그 확인

```bash
journalctl --user -t kde-suspend -f          # 사용자 데몬 로그
journalctl -b | grep -E "iptsd|quickspi|thc" # 시스템 hook 로그
```
