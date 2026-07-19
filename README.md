# kde-suspend

KDE Plasma (Surface/Wayland) 환경에서 LID 닫힘 / 파워키 화면 끄기 시 고부하 백그라운드 작업(Cargo, Node, 빌드 등) 자동 정지 + GUI 앱 suspend,
전원 연동, 절전 프로파일 자동 전환을 담당하는 데몬 모음. (AC/배터리 모두 지원)

## 빠른 설치 (권장 전체 설치)

```bash
# 1. 사용자 데몬 (sudo 불필요)
make install

# 2. 시스템 sleep hook (sudo 필요)
sudo make install-hooks

# 3. AC/배터리 프로파일 자동 전환 (sudo 필요)
sudo make install-profile

# 4. Win+B 프로파일 변경 시 EPP/CPU 주파수 동기화 (sudo 필요)
sudo make install-profile-sync
```

완전 삭제:
```bash
make uninstall
sudo make uninstall-hooks
sudo make uninstall-profile
sudo make uninstall-profile-sync
```

---

## 각 설치 단계 설명

### 1. `make install` — 사용자 데몬

| 데몬 | 역할 |
|------|------|
| `kde-lid-suspend` | LID 닫힘 또는 파워키/유휴 화면 끄기(DPMS) → 고성능 CPU 작업 정지 (GUI 앱 + cargo build, node, make, python 등 모든 백그라운드). AC/배터리 모두 동작. LID 열림 또는 화면 켜짐 시 복원. |
| `kde-focus-suspend` | 포커스 잃은 앱 → grace period 후 SIGSTOP, 포커스 복귀 → 즉시 SIGCONT |
| `kde-power-suspend` | AC 언플러그 + LID 닫힘 → `systemctl suspend` 자동 호출 |
| `kde-refresh-sync` | AC → 120Hz, 배터리 → 60Hz 로 내장 패널 리프레시레이트 전환. resume 후에도 재적용(아래 참고) |

`make install`은 `plasma-plasmashell.service` 드롭인(`install-plasmashell-respawn`)도 함께 깔아
`Restart=always`로 바꾼다. KWin이 resume 직후 QDBusConnection 스레드에서 abort 하는 사례가 있는데
(`kwin_wayland_wrapper`가 KWin은 되살리지만) plasmashell은 Wayland/D-Bus 연결이 끊기면
**exit 0(정상 종료)** 으로 죽기 때문에, 업스트림의 `Restart=on-failure`로는 되살아나지 않는다.
그 결과 창은 살아있는데 패널·데스크톱만 사라진 "반쯤 복구된" 세션이 된다.

`kde-refresh-sync`는 KWin이 D-Bus ping에 응답할 때만 `kscreen-doctor`를 호출한다. suspend/resume
구간에서 그냥 호출하면 Qt가 Wayland 디스플레이를 못 열고 xcb 플러그인으로 폴백 → 거기서도 실패 →
`qFatal()`로 abort하며 매번 코어덤프를 남긴다(`RLIMIT_CORE`로는 못 막는다 — core_pattern이
systemd-coredump로 파이프되면 커널이 한도를 무시함). 또한 resume(=긴 시간 점프)을 감지해 AC 상태가
그대로여도 리프레시레이트를 다시 적용한다.

### 2. `sudo make install-hooks` — 시스템 sleep hook

suspend/resume 시 root 권한이 필요한 작업. `/usr/lib/systemd/system-sleep/`에 설치됨.

| 훅 | 역할 |
|----|------|
| `suspend_and_hibernate_fix.sh` | suspend 전: iptsd 중지, THC/QuickSPI/SAM 모듈 제거 → resume 후: 모듈 재로드, iptsd 재시작 |
| `kde-suspend-network.sh` | suspend 전: WiFi/BT 상태 저장 후 끄기 → resume 후: 이전 상태 복구 |

### 3. `sudo make install-profile` — AC/배터리 프로파일 자동 전환

AC를 꽂거나 뽑을 때 udev가 즉시 감지해 프로파일을 전환함.

| 상황 | platform_profile | EPP | max_perf_pct |
|------|-----------------|-----|-------------|
| AC 연결 | low-power | balance_performance | 75% |
| 배터리 | low-power | balance_power | 60% |

### 4. `sudo make install-profile-sync` — Win+B 프로파일 동기화

KDE에서 수동으로 프로파일을 바꾸면 platform_profile만 바뀌고
EPP · max_perf_pct는 그대로임. 이 데몬이 1초마다 감지해 동기화함.

| 프로파일 | EPP | max_perf_pct |
|----------|-----|-------------|
| performance | performance | 100% |
| balanced-performance | balance_performance | 100% |
| balanced | balance_performance | 100% (EPP hint만, 하드 캡 없음) |
| low-power (AC) | balance_power | 75% |
| low-power (배터리) | balance_power | 60% |

### 5. 터치스크린 / 스타일러스 튜닝 (Surface Pro 10, iptsd)

`make install`에 포함되어 자동 적용됨(사용자 데몬 + `sudo make install-system`).
개별 재조정도 가능. Surface Pro 10 (THC/quickspi + iptsd) 기준으로 진단·측정한 값.

#### `install-iptsd-fix` — 스타일러스/터치 이중 입력 제거 (sudo)

`udev/51-iptsd-ignore-raw.rules`로 커널 raw `Touchscreen`·`Stylus` 장치를
libinput에서 숨김. 숨기지 않으면 raw 장치와 iptsd 가상 장치가 **동시에** 좌표를
보내 드래그/획이 튀고, 펜을 뗄 때 **갈고리 현상**이 생김. iptsd는 `/dev/hidraw0`을
직접 읽으므로 영향 없음.

#### `install-iptsd-resilient` — daemon-reload 내성 (sudo)

`/etc/systemd/system/iptsd@.service` **전체 유닛 오버라이드**로 업스트림
`iptsd@.service`에서 `BindsTo=%i.device`를 빼고 `StopWhenUnneeded=no`로 둔다.

**증상:** 하이버네이트/서스펜드에서 깨어나 터치가 잠깐 되다가 몇 분 뒤 다시 죽고,
모듈 리로드/재부팅 전까지 안 돌아옴. **웨지가 아님**(SET_REPORT 에러 없음, 하드웨어 정상).

**원인:** 내장 THC는 유휴 시 `runtime_status=suspended`로 autosuspend된다. 이 상태에서
`systemctl daemon-reload`(pacman 업그레이드가 `systemd-daemon-reload` 훅으로 **매번**
호출)가 일어나면 hidraw 장치가 udev `systemd` CURRENT_TAG를 잃고(`TAGS`엔 있으나
`CURRENT_TAGS`에서 빠짐) → `dev-hidrawN.device` 유닛이 inactive → `BindsTo`가 iptsd를
즉시 정지. `50-iptsd.rules`는 `ACTION=="add"`에서만 태그를 붙이는데 재-add 이벤트가 없어
영영 복구 안 됨. 하이버네이트 웨지(`kde-suspend-ipts-recover`)와는 별개이며, resume이
아니라 아무 패키지 업그레이드에서도 재발한다.

**왜 드롭인이 아니라 전체 오버라이드인가:** systemd는 `BindsTo=` 같은 의존성 지시자를
드롭인의 빈 값(`BindsTo=`)으로 **리셋할 수 없다**(빈 문자열 리셋은 `Documentation=` 등
일부 리스트 설정에만 정의됨). 실제로 드롭인으로는 `StopWhenUnneeded=no`만 먹고
`systemctl show -p BindsTo`엔 `dev-hidrawN.device`가 그대로 남았다. BindsTo를 없애는
유일한 방법이 전체 유닛 교체다. 내장 THC는 물리적으로 분리되지 않으므로 device 유닛에
iptsd 수명을 묶을 이유가 없다. 분리하면 daemon-reload를 넘어 iptsd가 살아남고, 실제 모듈
리로드 시엔 hidraw가 사라지며 iptsd가 종료 → 새 "add" 이벤트의 `SYSTEMD_WANTS`로 재시작된다.

> 업스트림 iptsd 패키지가 `ExecStart`/`Type`을 바꾸면 `systemd-system/iptsd@.service`를
> `/usr/lib/systemd/system/iptsd@.service`와 diff해 재동기화할 것.

확인: `systemctl show iptsd@dev-hidraw0.service -p BindsTo -p StopWhenUnneeded`
→ `BindsTo=`(빈 값), `StopWhenUnneeded=no` 이어야 함.

즉시 복구(이미 죽어 있을 때, root): `sudo udevadm trigger --action=add /sys/class/hidraw/hidraw0`

#### `install-xournalpp-conf` — XournalPP 펜 스무딩 (sudo 불필요, 사용자 설정)

펜은 THC 컨트롤러에서 **고정 ~66Hz**로 들어와(전력/CPU/커널/iptsd로 못 올림) 곡선이
다각형처럼 끊기고 획 끝에 갈고리가 남음. XournalPP 입력 안정화기로 다운스트림 보완.
`settings.xml`을 백업(`*.kde-suspend.bak`) 후 수정하며, XournalPP 실행 중이면 안전하게 스킵.

| 변수 | 기본값 | 설명 |
|------|--------|------|
| `XPP_STABILIZER` | `inertia` | `inertia`(필기+곡선 최적, 지연 없음) / `averaging`(곡선 더 매끄럽지만 느림) / `off` |

```bash
make install-xournalpp-conf XPP_STABILIZER=averaging   # 프리셋 변경
make uninstall-xournalpp-conf                          # 백업으로 복원
```

#### `install-iptsd-calib` — 터치 접촉 캘리브레이션 (sudo)

동봉된 `iptsd-calibrate` 출력(접촉 Size/Aspect 범위)을 `/etc/iptsd.d/91-calibration-*.conf`로
설치. slack이 클수록 작은 접촉을 수용(민감↑, 유령↑).

| 변수 | 기본값 | 설명 |
|------|--------|------|
| `IPTSD_CALIB` | `2mm` | `0mm`(엄격, SizeMin 0.686) / `2mm`(중간, 0.500) / `10mm`(느슨, 0.100) |

#### `install-iptsd-sensitivity` — 터치 검출 민감도 (sudo)

`/etc/iptsd.d/92-kde-suspend-touch.conf` 드롭인으로 검출 바닥을 낮춰 가볍고 순간적인
터치/flick을 잡음. 기본값은 실측(작은탭 20/20, 유령 0)으로 정한 값. `Deactivation`은
`Activation − 2`로 자동 계산(히스테리시스 역전 방지).

| 변수 | 기본값 | 설명 |
|------|--------|------|
| `IPTSD_NEUTRAL` | `5` | heatmap 노이즈 바닥 (기기 기본 10, 낮을수록 민감) |
| `IPTSD_ACTIVATION` | `14` | 접촉 시작 임계 (기기 기본 20) |

```bash
# 유령 터치(안 눌렀는데 눌림)가 생기면 덜 민감하게
make install-iptsd-sensitivity IPTSD_NEUTRAL=6 IPTSD_ACTIVATION=16
make uninstall-iptsd-sensitivity                       # 드롭인 제거(기본값 복귀)

# 현재 유효 임계값 확인
sudo scripts/iptsd-sensitivity.sh show
```

---

## 관리 명령어

```bash
make status      # 서비스 상태 + 정지된 PID / 네트워크 / WiFi·BT 상태
make enable      # 사용자 서비스 전체 활성화
make disable     # 사용자 서비스 전체 비활성화
make resume-all  # 정지된 모든 프로세스 수동 복원 (비상용)
```

---

## 의존성

| 패키지 | 용도 | 설치 여부 |
|--------|------|-----------|
| `glib2` (`gdbus`) | LID/AC 이벤트 감지 | 필수 |
| `libpulse` (`pactl`) | 오디오 재생 감지 | 필수 |
| `systemd` | 서비스 관리 | 필수 |
| `networkmanager` (`nmcli`) 또는 `util-linux` (`rfkill`) | WiFi 제어 | 필수 |
| `bluez` (`bluetoothctl`) 또는 `rfkill` | BT 제어 | 필수 |
| `iptsd` | 터치/스타일러스 데몬 | 필수 |
| `kdotool` (AUR) | 윈도우 PID 추적 (KDE Wayland) | focus-suspend 필수 |
| `xdotool` | 윈도우 PID 추적 (X11/XWayland 대안) | focus-suspend 대안 |

```bash
# Arch Linux
sudo pacman -S glib2 libpulse networkmanager bluez-utils
yay -S kdotool   # KDE Wayland 환경
```

---

## 설정 커스터마이즈

`/etc/kde-suspend.conf` 파일 생성으로 기본값 덮어쓰기 가능:

```bash
# AC/배터리 프로파일 (install-profile 관련)
PROFILE_AC=low-power
PROFILE_BAT=low-power
MAX_PERF_AC=75
MAX_PERF_BAT=60

# Win+B 동기화 (install-profile-sync 관련)
SYNC_MAX_PERF_LOW_POWER_AC=75
SYNC_MAX_PERF_LOW_POWER_BAT=60
SYNC_MAX_PERF_BALANCED=100     # balanced는 하드 캡 없음 (EPP만)

# 사용자 데몬 타이밍 (install 관련)
KDE_SUSPEND_GRACE=3            # 포커스 잃은 후 suspend 대기 (초)
KDE_SUSPEND_POLL=2             # focus-suspend 폴링 간격 (초)
KDE_SUSPEND_AC_GRACE=10        # AC 언플러그 후 suspend 대기 (초)
```

변경 후 사용자 데몬 재시작:
```bash
systemctl --user daemon-reload
systemctl --user restart kde-lid-suspend kde-focus-suspend kde-power-suspend
```

프로파일 sync 데몬 재시작:
```bash
sudo systemctl restart kde-suspend-profile-sync
```

---

## 로그

```bash
journalctl --user -t kde-suspend -f              # 사용자 데몬 로그
journalctl -t kde-suspend-profile -f             # AC 프로파일 전환 로그
journalctl -t kde-suspend-profile-sync -f        # Win+B 동기화 로그
journalctl -b | grep -E "iptsd|quickspi|thc"     # 시스템 hook 로그
```

---

## 구조

```
kde-suspend/
├── Makefile
├── daemons/              # 사용자 레벨 데몬 (systemd --user)
│   ├── common.sh
│   ├── lid-suspend.sh
│   ├── focus-suspend.sh
│   ├── power-suspend.sh
│   └── profile-sync.sh   # platform_profile 변경 감지 → EPP/max_perf 동기화
├── hooks/                # 시스템 sleep hook (sudo 설치)
│   ├── suspend_and_hibernate_fix.sh
│   ├── kde-suspend-network.sh
│   └── ac-profile.sh     # AC 이벤트 → 프로파일 즉시 전환
├── systemd/              # 사용자 서비스
│   ├── kde-lid-suspend.service
│   ├── kde-focus-suspend.service
│   └── kde-power-suspend.service
├── systemd-system/       # 시스템 서비스 (sudo 설치)
│   └── kde-suspend-profile-sync.service
├── scripts/              # 헬퍼 스크립트
│   ├── xpp-stabilizer.sh      # XournalPP 펜 스무딩 프리셋
│   ├── iptsd-calib.sh         # 터치 접촉 캘리브레이션 선택
│   └── iptsd-sensitivity.sh   # 터치 검출 민감도 드롭인
└── udev/
    ├── 99-kde-suspend-profile.rules
    └── 51-iptsd-ignore-raw.rules   # raw 터치/스타일러스 이중 입력 차단
```
