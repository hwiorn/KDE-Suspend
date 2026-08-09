LIB_DIR      := $(HOME)/.local/lib/kde-suspend
SYSTEMD_DIR  := $(HOME)/.config/systemd/user
RUNTIME_DIR  := $(or $(XDG_RUNTIME_DIR),/run/user/$(shell id -u))
SLEEP_HOOK_DIR := /usr/lib/systemd/system-sleep
SYS_LIB_DIR  := /usr/local/lib/kde-suspend
UDEV_DIR     := /etc/udev/rules.d
SLEEP_CONF_DIR := /etc/systemd/sleep.conf.d
LOGIND_CONF_DIR := /etc/systemd/logind.conf.d
SYSTEMD_UNIT_DIR := /etc/systemd/system

# System-wide override file sourced by ac-profile.sh and profile-sync.sh.
KDE_SUSPEND_CONF := /etc/kde-suspend.conf
# Battery CPU cap (intel_pstate max_perf_pct). Override: make install MAX_PERF_BAT=50
MAX_PERF_BAT ?= 40

# XournalPP input stabilizer preset. The Surface pen reports at a fixed ~66Hz
# (15ms/frame from the THC controller — not raisable from userspace), which
# makes curves choppy and leaves a "hook" at stroke end. We smooth downstream.
#   inertia  = default; best for handwriting + curves, no perceptible lag
#   averaging= very smooth curves but laggy (poor for text)
#   off      = disable
# Override: make install XPP_STABILIZER=averaging   (or XPP_MASS=6 XPP_DRAG=0.4)
XPP_STABILIZER ?= inertia
XPP_MASS       ?= 5
XPP_DRAG       ?= 0.5
XPP_BUFFER     ?= 12

# Touch tuning (iptsd). NeutralValue + ActivationThreshold = detection floor:
# lower catches lighter/smaller/briefer contacts (fewer missed taps & flicks),
# higher rejects ghosts. Device default is 10/20; we ship 5/14 (measured 20/20
# small-tap detection, 0 ghosts). IPTSD_CALIB selects the shipped contact-size
# calibration slack: 0mm (strict) / 2mm (medium, default) / 10mm (loose).
# Override: make install IPTSD_NEUTRAL=6 IPTSD_ACTIVATION=16 IPTSD_CALIB=10mm
IPTSD_NEUTRAL     ?= 5
IPTSD_ACTIVATION  ?= 14
IPTSD_CALIB       ?= 2mm

.PHONY: install uninstall install-user uninstall-user \
        install-conf uninstall-conf \
        install-system uninstall-system \
        install-hooks uninstall-hooks \
        install-profile uninstall-profile \
        install-profile-sync uninstall-profile-sync \
        install-hibernate-conf uninstall-hibernate-conf \
        install-logind-conf uninstall-logind-conf \
        install-freeze-sessions uninstall-freeze-sessions \
        verify-hibernate-resume install-hibernate-resume install-sleep-fixes \
        install-powerdevil-conf uninstall-powerdevil-conf \
        install-plasmashell-respawn uninstall-plasmashell-respawn \
        install-kwin-brightness-conf uninstall-kwin-brightness-conf \
        disable-auto-brightness \
        install-iptsd-fix uninstall-iptsd-fix \
        install-ipts-resume uninstall-ipts-resume \
        ipts-settle ipts-stats ipts-test \
        install-iptsd-resilient uninstall-iptsd-resilient \
        install-xournalpp-conf uninstall-xournalpp-conf \
        install-iptsd-calib uninstall-iptsd-calib \
        install-iptsd-sensitivity uninstall-iptsd-sensitivity \
        install-sp10-fixes uninstall-sp10-fixes \
        enable disable status check-deps resume-all

# ── Full install / uninstall (run as normal user, not sudo) ──────────
install: check-deps
	@if [ "$$(id -u)" = "0" ]; then \
	    echo "ERROR: run 'make install' as a regular user, not sudo."; \
	    echo "       sudo is invoked automatically for system components."; \
	    exit 1; \
	fi
	$(MAKE) install-user
	@echo "==> Installing system components (sudo required)..."
	sudo $(MAKE) install-system
	@echo ""
	@echo "  Installation complete."
	@echo ""

uninstall:
	@if [ "$$(id -u)" = "0" ]; then \
	    echo "ERROR: run 'make uninstall' as a regular user, not sudo."; \
	    exit 1; \
	fi
	$(MAKE) resume-all uninstall-user
	@echo "==> Removing system components (sudo required)..."
	sudo $(MAKE) uninstall-system
	@echo ""
	@echo "  Uninstallation complete."
	@echo ""

# ── System-only targets (called via sudo internally) ─────────────────
install-system: install-conf install-hooks install-profile install-profile-sync install-hibernate-conf \
    install-logind-conf install-freeze-sessions install-hibernate-resume install-iptsd-fix \
    install-ipts-resume install-iptsd-resilient install-iptsd-calib install-iptsd-sensitivity install-sp10-fixes

uninstall-system: uninstall-conf uninstall-hooks uninstall-profile uninstall-profile-sync uninstall-hibernate-conf \
    uninstall-logind-conf uninstall-freeze-sessions uninstall-iptsd-fix uninstall-ipts-resume \
    uninstall-iptsd-resilient uninstall-iptsd-calib uninstall-iptsd-sensitivity uninstall-sp10-fixes

# ── User daemons + services (no sudo) ────────────────────────────────
install-user: check-deps install-powerdevil-conf install-plasmashell-respawn disable-auto-brightness install-xournalpp-conf
	@echo "==> Installing scripts..."
	mkdir -p $(LIB_DIR)
	install -m 755 daemons/common.sh          $(LIB_DIR)/
	install -m 755 daemons/lid-suspend.sh     $(LIB_DIR)/
	install -m 755 daemons/focus-suspend.sh   $(LIB_DIR)/
	install -m 755 daemons/power-suspend.sh   $(LIB_DIR)/
	install -m 755 daemons/refresh-sync.sh    $(LIB_DIR)/
	@echo "==> Installing systemd user services..."
	mkdir -p $(SYSTEMD_DIR)
	cp systemd/kde-lid-suspend.service     $(SYSTEMD_DIR)/
	cp systemd/kde-focus-suspend.service   $(SYSTEMD_DIR)/
	cp systemd/kde-power-suspend.service   $(SYSTEMD_DIR)/
	cp systemd/kde-refresh-sync.service    $(SYSTEMD_DIR)/
	systemctl --user daemon-reload
	@echo "==> Enabling & starting user services..."
	systemctl --user enable --now kde-lid-suspend.service
	systemctl --user enable --now kde-focus-suspend.service
	systemctl --user enable --now kde-power-suspend.service
	systemctl --user enable --now kde-refresh-sync.service

uninstall-user: resume-all uninstall-powerdevil-conf uninstall-plasmashell-respawn uninstall-kwin-brightness-conf uninstall-xournalpp-conf
	@echo "==> Stopping & disabling user services..."
	-systemctl --user disable --now kde-lid-suspend.service   2>/dev/null
	-systemctl --user disable --now kde-focus-suspend.service 2>/dev/null
	-systemctl --user disable --now kde-power-suspend.service 2>/dev/null
	-systemctl --user disable --now kde-refresh-sync.service  2>/dev/null
	@echo "==> Removing files..."
	rm -f  $(SYSTEMD_DIR)/kde-lid-suspend.service
	rm -f  $(SYSTEMD_DIR)/kde-focus-suspend.service
	rm -f  $(SYSTEMD_DIR)/kde-power-suspend.service
	rm -f  $(SYSTEMD_DIR)/kde-refresh-sync.service
	rm -rf $(LIB_DIR)
	systemctl --user daemon-reload

# ── System sleep hooks (requires sudo) ───────────────────────────────
install-hooks:
	@echo "==> Installing system sleep hooks to $(SLEEP_HOOK_DIR)..."
	install -m 755 hooks/kde-suspend-network.sh              $(SLEEP_HOOK_DIR)/
	install -m 755 hooks/kde-suspend-hibernate-guard.sh      $(SLEEP_HOOK_DIR)/
	install -m 755 hooks/kde-suspend-resume-cont.sh          $(SLEEP_HOOK_DIR)/
	@echo "==> Removing obsolete module-reload touch hook (superseded by kde-suspend-ipts-resume.service)..."
	rm -f $(SLEEP_HOOK_DIR)/suspend_and_hibernate_fix.sh
	@echo ""
	@echo "  System sleep hooks installed."
	@echo ""

uninstall-hooks:
	@echo "==> Removing system sleep hooks..."
	rm -f $(SLEEP_HOOK_DIR)/suspend_and_hibernate_fix.sh
	rm -f $(SLEEP_HOOK_DIR)/kde-suspend-network.sh
	rm -f $(SLEEP_HOOK_DIR)/kde-suspend-hibernate-guard.sh
	rm -f $(SLEEP_HOOK_DIR)/kde-suspend-resume-cont.sh
	@echo ""
	@echo "  System sleep hooks removed."
	@echo ""

# ── Touchscreen resume recovery (requires sudo) ──────────────────────
# Single owner of post-resume Surface touchscreen recovery (PCI remove/rescan).
# Absorbs and replaces the standalone /usr/bin/ipts-reload.sh + ipts-resume.service,
# which previously raced the module-reload hook over the same device.
install-ipts-resume:
	@echo "==> Installing touchscreen resume recovery..."
	mkdir -p $(SYS_LIB_DIR)
	install -m 755 daemons/ipts-resume.sh $(SYS_LIB_DIR)/
	install -m 755 hooks/kde-suspend-ipts-resume.sh $(SLEEP_HOOK_DIR)/
	@echo "==> Removing conflicting/obsolete touch-recovery mechanisms..."
	-systemctl disable --now ipts-resume.service 2>/dev/null || true
	-systemctl disable --now kde-suspend-ipts-resume.service 2>/dev/null || true
	rm -f $(SYSTEMD_UNIT_DIR)/ipts-resume.service
	rm -f $(SYSTEMD_UNIT_DIR)/kde-suspend-ipts-resume.service
	rm -f /usr/bin/ipts-reload.sh
	systemctl daemon-reload
	@echo ""
	@echo "  Touchscreen recovery installed: fires from system-sleep 'post'"
	@echo "  hook the instant we resume (no ~10s wait for broken auto-resume)."
	@echo "  Conflicting ipts-reload.sh / *.service mechanisms removed."
	@echo ""
	@echo "  Tuning:  make ipts-settle SECS=4   (delay before the first reload)"
	@echo "  Measure: make ipts-stats           (try-1 success rate per delay)"
	@echo ""

# ── Touchscreen recovery tuning / measurement ────────────────────────
# The recovery reloads intel_quickspi ~1.3s after resume. Historically only
# ~47% of resumes recovered on that first reload; the rest needed a second or
# third, each costing ~15s of dead touch. Suspected cause: the reload lands
# before the THC's power/ACPI state has settled. `ipts-settle` sets the delay
# so that can be tested; `ipts-stats` reports the outcome per delay value.
SECS ?= 4
ipts-settle:
	@echo "==> Setting pre-reload settle delay to $(SECS)s..."
	@printf '# kde-suspend touchscreen recovery tuning.\n# Sourced by %s/ipts-resume.sh.\n# Seconds to wait after resume before the first intel_quickspi reload.\n# 0 = reload immediately (historical behaviour).\nKDE_SUSPEND_IPTS_S_PRE=%s\n' \
		"$(SYS_LIB_DIR)" "$(SECS)" > /etc/kde-suspend-ipts.conf
	@echo ""
	@echo "  /etc/kde-suspend-ipts.conf: KDE_SUSPEND_IPTS_S_PRE=$(SECS)"
	@echo "  Takes effect on the next resume. Collect several suspend/resume"
	@echo "  cycles, then compare with: make ipts-stats"
	@echo ""

ipts-stats:
	@scripts/ipts-recovery-stats.sh "$(if $(SINCE),$(SINCE),-30 days)"

ipts-test:
	@scripts/test-ipts-wedge-detect.sh

uninstall-ipts-resume:
	@echo "==> Removing touchscreen resume recovery..."
	-systemctl disable --now kde-suspend-ipts-resume.service 2>/dev/null || true
	rm -f $(SYSTEMD_UNIT_DIR)/kde-suspend-ipts-resume.service
	rm -f $(SLEEP_HOOK_DIR)/kde-suspend-ipts-resume.sh
	rm -f $(SYS_LIB_DIR)/ipts-resume.sh
	rm -f /etc/kde-suspend-ipts.conf
	systemctl daemon-reload
	@echo ""
	@echo "  Touchscreen resume recovery removed."
	@echo "  (incl. /etc/kde-suspend-ipts.conf — any 'make ipts-settle' tuning)"
	@echo ""

# ── iptsd daemon-reload resilience (requires sudo) ───────────────────
# Upstream iptsd@.service uses BindsTo=%i.device + StopWhenUnneeded=yes, which
# makes systemd STOP iptsd whenever the hidraw device unit goes inactive. On the
# built-in Surface THC that happens spuriously on `systemctl daemon-reload`
# (fired by every pacman upgrade) while the THC is runtime-suspended: the device
# drops its udev `systemd` CURRENT_TAG, the device unit goes inactive, iptsd is
# torn down, and nothing restarts it -> touch dies until a module reload.
#
# BindsTo= cannot be reset by a drop-in (systemd only supports empty-string reset
# for a few list settings, not dependency directives), so we install a FULL unit
# override that keeps everything from upstream except BindsTo, plus
# StopWhenUnneeded=no. Restarting the running instance would kill live touch, so
# the running iptsd is left alone; the override takes effect on its next start.
install-iptsd-resilient:
	@echo "==> Installing iptsd daemon-reload resilience (full unit override)..."
	@# Drop any earlier (ineffective) drop-in from a previous version.
	rm -f $(SYSTEMD_UNIT_DIR)/iptsd@.service.d/10-kde-suspend-resilient.conf
	-rmdir $(SYSTEMD_UNIT_DIR)/iptsd@.service.d 2>/dev/null || true
	install -m 644 systemd-system/iptsd@.service $(SYSTEMD_UNIT_DIR)/iptsd@.service
	systemctl daemon-reload
	@echo ""
	@echo "  iptsd override installed (BindsTo dropped). Verify with:"
	@echo "    systemctl show iptsd@dev-hidraw0.service -p BindsTo -p StopWhenUnneeded"
	@echo "  Expect: BindsTo=  (empty)  and  StopWhenUnneeded=no"
	@echo "  Takes effect on iptsd's next start; touch no longer dies on daemon-reload."
	@echo ""

uninstall-iptsd-resilient:
	@echo "==> Removing iptsd daemon-reload resilience override..."
	rm -f $(SYSTEMD_UNIT_DIR)/iptsd@.service
	@# Also clean up the legacy drop-in if present.
	rm -f $(SYSTEMD_UNIT_DIR)/iptsd@.service.d/10-kde-suspend-resilient.conf
	-rmdir $(SYSTEMD_UNIT_DIR)/iptsd@.service.d 2>/dev/null || true
	systemctl daemon-reload
	@echo ""
	@echo "  iptsd override removed (reverts to upstream BindsTo behavior)."
	@echo ""

# ── Surface Pro 10 button fixes (requires sudo) ──────────────────────
# Adapted from linux-surface PR #2159: boot-time soc_button_array reload for
# reliable power/volume buttons.
#
# NOTE: the THC0 (0000:00:10.0 digitizer) touchscreen-wake udev rule was
# REMOVED. Enabling THC0 as a wake source made spurious touch wakes pull the
# machine out of s2idle before the suspend-then-hibernate RTC timer elapsed, so
# systemd kept re-suspending and never hibernated — the battery drained in
# s2idle over ~2 days. Lid-open (ACPI PNP0C0D) and the power button still wake
# the machine; only tap-the-screen-to-wake is gone.
install-sp10-fixes:
	@echo "==> Installing Surface Pro 10 button fixes..."
	@echo "==> Disabling THC0 wakeup (would block suspend-then-hibernate)..."
	-sh -c 'echo disabled > /sys/bus/pci/devices/0000:00:10.0/power/wakeup' 2>/dev/null || true
	rm -f $(UDEV_DIR)/99-kde-suspend-thc-wakeup.rules
	udevadm control --reload-rules || true
	install -m 644 systemd-system/kde-suspend-buttons.service $(SYSTEMD_UNIT_DIR)/
	systemctl daemon-reload
	systemctl enable --now kde-suspend-buttons.service
	@echo ""
	@echo "  SP10 button reload installed. (THC0 touchscreen-wake removed.)"
	@echo ""

uninstall-sp10-fixes:
	@echo "==> Removing Surface Pro 10 button fixes..."
	-systemctl disable --now kde-suspend-buttons.service 2>/dev/null || true
	rm -f $(SYSTEMD_UNIT_DIR)/kde-suspend-buttons.service
	systemctl daemon-reload
	@echo ""
	@echo "  SP10 button fixes removed."
	@echo ""

# ── AC profile auto-switch (requires sudo) ───────────────────────────
install-profile:
	@echo "==> Installing AC profile switcher to $(SYS_LIB_DIR)..."
	mkdir -p $(SYS_LIB_DIR)
	install -m 755 hooks/ac-profile.sh $(SYS_LIB_DIR)/
	@echo "==> Installing udev rule to $(UDEV_DIR)..."
	install -m 644 udev/99-kde-suspend-profile.rules $(UDEV_DIR)/
	udevadm control --reload
	udevadm trigger --subsystem-match=power_supply
	@echo ""
	@echo "  AC profile switcher installed. AC→balanced  Battery→low-power"
	@echo "  Override defaults in /etc/kde-suspend.conf"
	@echo ""

uninstall-profile:
	@echo "==> Removing AC profile switcher..."
	rm -f $(UDEV_DIR)/99-kde-suspend-profile.rules
	rm -f $(SYS_LIB_DIR)/ac-profile.sh
	udevadm control --reload
	@echo ""
	@echo "  AC profile switcher removed."
	@echo ""

# ── Override config (requires sudo) ──────────────────────────────────
# Writes CPU/power overrides to /etc/kde-suspend.conf idempotently (preserves
# any other keys the user added). ac-profile.sh applies them on the next udev
# power trigger (done by install-profile) and profile-sync.sh on restart (done
# by install-profile-sync), so a full `make install` makes them take effect.
install-conf:
	@echo "==> Writing CPU/power overrides to $(KDE_SUSPEND_CONF)..."
	@touch $(KDE_SUSPEND_CONF)
	@grep -q '^# kde-suspend overrides' $(KDE_SUSPEND_CONF) || \
	    sed -i '1i # kde-suspend overrides' $(KDE_SUSPEND_CONF)
	@for kv in "MAX_PERF_BAT=$(MAX_PERF_BAT)" "SYNC_MAX_PERF_LOW_POWER_BAT=$(MAX_PERF_BAT)"; do \
	    k=$${kv%%=*}; \
	    if grep -q "^$$k=" $(KDE_SUSPEND_CONF); then \
	        sed -i "s|^$$k=.*|$$kv|" $(KDE_SUSPEND_CONF); \
	    else echo "$$kv" >> $(KDE_SUSPEND_CONF); fi; \
	done
	@echo "  $(KDE_SUSPEND_CONF) (battery CPU cap = $(MAX_PERF_BAT)%):"
	@sed 's/^/    /' $(KDE_SUSPEND_CONF)
	@echo ""

uninstall-conf:
	@echo "==> Removing CPU/power overrides from $(KDE_SUSPEND_CONF)..."
	-@[ -f $(KDE_SUSPEND_CONF) ] && \
	    sed -i '/^MAX_PERF_BAT=/d; /^SYNC_MAX_PERF_LOW_POWER_BAT=/d' $(KDE_SUSPEND_CONF) || true
	@echo "  (other keys, if any, left intact)"
	@echo ""

# ── Profile sync daemon (requires sudo) ──────────────────────────────
install-profile-sync:
	@echo "==> Installing profile-sync daemon to $(SYS_LIB_DIR)..."
	mkdir -p $(SYS_LIB_DIR)
	install -m 755 daemons/profile-sync.sh $(SYS_LIB_DIR)/
	@echo "==> Installing system service..."
	install -m 644 systemd-system/kde-suspend-profile-sync.service /etc/systemd/system/
	systemctl daemon-reload
	systemctl enable kde-suspend-profile-sync.service
	systemctl restart kde-suspend-profile-sync.service
	@echo ""
	@echo "  Profile sync installed. Win+B changes now apply EPP + max_perf_pct."
	@echo "  Tune mappings in /etc/kde-suspend.conf"
	@echo ""

uninstall-profile-sync:
	@echo "==> Removing profile-sync daemon..."
	-systemctl disable --now kde-suspend-profile-sync.service 2>/dev/null
	rm -f /etc/systemd/system/kde-suspend-profile-sync.service
	rm -f $(SYS_LIB_DIR)/profile-sync.sh
	systemctl daemon-reload
	@echo ""
	@echo "  Profile sync removed."
	@echo ""

# ── Hibernate sleep config (requires sudo) ───────────────────────────
install-hibernate-conf:
	@echo "==> Installing systemd sleep config to $(SLEEP_CONF_DIR)..."
	mkdir -p $(SLEEP_CONF_DIR)
	printf '[Sleep]\nHibernateDelaySec=8h\nHibernateOnACPower=no\n' \
	    > $(SLEEP_CONF_DIR)/kde-suspend-hibernate.conf
	@echo ""
	@echo "  Hibernate config installed. (8h delay, AC: no hibernate, default S4 mode)"
	@echo ""

uninstall-hibernate-conf:
	@echo "==> Removing systemd sleep config..."
	rm -f $(SLEEP_CONF_DIR)/kde-suspend-hibernate.conf
	@echo ""
	@echo "  Hibernate config removed."
	@echo ""

# ── logind: power key + suspend-then-hibernate (requires sudo) ───────
install-logind-conf:
	@echo "==> Installing logind config to $(LOGIND_CONF_DIR)..."
	mkdir -p $(LOGIND_CONF_DIR)
	install -m 644 systemd-logind/kde-suspend-logind.conf $(LOGIND_CONF_DIR)/
	@if systemctl reload systemd-logind 2>/dev/null; then \
	    echo "  logind reloaded (config active, session kept)."; \
	else \
	    echo "  WARN: logind reload failed — reboot to apply (do NOT restart logind from Plasma)."; \
	fi
	@echo ""
	@echo "  logind: HandlePowerKey=ignore, SleepOperation=suspend-then-hibernate"
	@echo ""

uninstall-logind-conf:
	@echo "==> Removing logind config..."
	rm -f $(LOGIND_CONF_DIR)/kde-suspend-logind.conf
	@if systemctl reload systemd-logind 2>/dev/null; then \
	    echo "  logind reloaded."; \
	else \
	    echo "  Reboot to fully restore previous logind settings."; \
	fi
	@echo ""
	@echo "  logind config removed."
	@echo ""

# ── Re-enable session freeze for sleep (requires sudo) ───────────────
FREEZE_DROPIN := kde-suspend-freeze-sessions.conf
FREEZE_UNITS := systemd-suspend systemd-hibernate systemd-hybrid-sleep systemd-suspend-then-hibernate

install-freeze-sessions:
	@echo "==> Overriding NVIDIA no-freeze drop-in on sleep units..."
	@for u in $(FREEZE_UNITS); do \
	    mkdir -p $(SYSTEMD_UNIT_DIR)/$$u.service.d; \
	    install -m 644 systemd-system/$(FREEZE_DROPIN) \
	        $(SYSTEMD_UNIT_DIR)/$$u.service.d/; \
	done
	systemctl daemon-reload
	@echo ""
	@echo "  SYSTEMD_SLEEP_FREEZE_USER_SESSIONS=1 on all sleep units."
	@echo ""

uninstall-freeze-sessions:
	@echo "==> Removing session-freeze overrides..."
	@for u in $(FREEZE_UNITS); do \
	    rm -f $(SYSTEMD_UNIT_DIR)/$$u.service.d/$(FREEZE_DROPIN); \
	done
	systemctl daemon-reload
	@echo ""
	@echo "  Session-freeze overrides removed."
	@echo ""

verify-hibernate-resume:
	@chmod +x scripts/verify-hibernate-resume.sh
	@scripts/verify-hibernate-resume.sh

install-hibernate-resume:
	@chmod +x scripts/verify-hibernate-resume.sh
	@echo "==> Checking hibernate/resume prerequisites..."
	-@scripts/verify-hibernate-resume.sh
	@echo "==> Regenerating initramfs (resume hook)..."
	mkinitcpio -P
	@echo ""
	@echo "  initramfs rebuilt. If verify reported resume_offset mismatch,"
	@echo "  update /etc/default/grub and run: sudo grub-mkconfig -o /boot/grub/grub.cfg"
	@echo "  If swap < RAM, expand /swap/swapfile before relying on hibernate."
	@echo ""

# Convenience: logind + freeze + hibernate resume only (sudo)
# logind.conf last: reload only (never restart — that kicks Plasma/SDDM)
install-sleep-fixes: install-freeze-sessions install-hibernate-resume install-logind-conf
	@echo ""
	@echo "  Sleep/hibernate fixes installed."
	@echo "  (No suspend/hibernate during install — if the screen glitched, that was logind restart on an older Makefile.)"
	@echo ""

# ── IPTSD raw device fix (requires sudo) ─────────────────────────────
install-iptsd-fix:
	@echo "==> Installing IPTSD raw touchscreen ignore rule to $(UDEV_DIR)..."
	install -m 644 udev/51-iptsd-ignore-raw.rules $(UDEV_DIR)/
	udevadm control --reload
	udevadm trigger --subsystem-match=input --action=change
	@echo ""
	@echo "  IPTSD fix installed. Raw touchscreen hidden from libinput."
	@echo ""

uninstall-iptsd-fix:
	@echo "==> Removing IPTSD raw touchscreen ignore rule..."
	rm -f $(UDEV_DIR)/51-iptsd-ignore-raw.rules
	udevadm control --reload
	@echo ""
	@echo "  IPTSD fix removed."
	@echo ""

# ── XournalPP pen stabilizer (no sudo, user config) ──────────────────
# Smooths the Surface pen's fixed ~66Hz input (choppy curves + end-hook).
# Skips safely if XournalPP is running (it rewrites settings.xml on exit)
# or if settings.xml does not exist yet. Backs up to *.kde-suspend.bak.
install-xournalpp-conf:
	@chmod +x scripts/xpp-stabilizer.sh
	@echo "==> Configuring XournalPP input stabilizer ($(XPP_STABILIZER))..."
	@XPP_MASS=$(XPP_MASS) XPP_DRAG=$(XPP_DRAG) XPP_BUFFER=$(XPP_BUFFER) \
	    scripts/xpp-stabilizer.sh $(XPP_STABILIZER)
	@echo ""
	@echo "  XournalPP stabilizer = $(XPP_STABILIZER) (compensates Surface pen 66Hz)."
	@echo "  Switch preset: make install-xournalpp-conf XPP_STABILIZER=averaging"
	@echo "  Revert:        make uninstall-xournalpp-conf"
	@echo ""

uninstall-xournalpp-conf:
	@echo "==> Reverting XournalPP input stabilizer to pre-install backup..."
	@scripts/xpp-stabilizer.sh restore || true
	@echo ""

# ── Touch contact calibration (requires sudo) ────────────────────────
# Installs the shipped iptsd-calibrate output (contact Size/Aspect bounds) as
# the active drop-in. Slack level via IPTSD_CALIB={0mm|2mm|10mm}.
install-iptsd-calib:
	@chmod +x scripts/iptsd-calib.sh
	@echo "==> Installing iptsd touch calibration ($(IPTSD_CALIB))..."
	scripts/iptsd-calib.sh $(IPTSD_CALIB)
	@echo ""

uninstall-iptsd-calib:
	@echo "==> Removing iptsd touch calibration drop-in..."
	rm -f /etc/iptsd.d/91-calibration-045E-0C7F.conf
	-iptsd-systemd -- restart 2>/dev/null || true
	@echo ""

# ── Touch sensitivity (requires sudo) ────────────────────────────────
# NeutralValue drop-in: lower catches lighter/briefer flick contacts.
install-iptsd-sensitivity:
	@chmod +x scripts/iptsd-sensitivity.sh
	@echo "==> Setting iptsd touch floor Neutral=$(IPTSD_NEUTRAL) Activation=$(IPTSD_ACTIVATION)..."
	scripts/iptsd-sensitivity.sh $(IPTSD_NEUTRAL) $(IPTSD_ACTIVATION)
	@echo ""
	@echo "  Touch sensitivity Neutral=$(IPTSD_NEUTRAL)/Activation=$(IPTSD_ACTIVATION) (lower=more sensitive)."
	@echo "  Retune if ghost touches appear: make install-iptsd-sensitivity IPTSD_NEUTRAL=6 IPTSD_ACTIVATION=16"
	@echo ""

uninstall-iptsd-sensitivity:
	@echo "==> Removing iptsd touch sensitivity drop-in..."
	@scripts/iptsd-sensitivity.sh off || true
	@echo ""

# ── Powerdevil display config (no sudo) ──────────────────────────────
# NOTE: dim must be disabled with DimDisplayWhenIdle=false, NOT DimDisplayIdleTimeoutSec=0.
# Timeout 0 means "dim after 0 seconds": powerdevil then re-applies brightness on
# every input event, each apply triggers a KWin output reconfiguration which warps
# the pointer to its current position, and during a touch window drag KWin's
# MoveResizeFilter treats that warp as drag input — the window bounces between
# the touch point and the stale cursor position (touch drag "튐" bug).
install-powerdevil-conf:
	@echo "==> Configuring powerdevil display settings..."
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key DimDisplayWhenIdle false
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key UseProfileSpecificDisplayBrightness false
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key DimDisplayWhenIdle false
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key UseProfileSpecificDisplayBrightness false
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key DimDisplayIdleTimeoutSec --delete
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key DimDisplayIdleTimeoutSec --delete
	@echo "==> Disabling powerdevil auto-suspend (kde-suspend daemon owns sleep policy)..."
	kwriteconfig6 --file powerdevilrc --group "AC" --group "SuspendAndShutdown" --key AutoSuspendAction 0
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "SuspendAndShutdown" --key AutoSuspendAction 0
	kwriteconfig6 --file powerdevilrc --group "LowBattery" --group "SuspendAndShutdown" --key AutoSuspendAction 0
	systemctl --user restart plasma-powerdevil
	@echo ""
	@echo "  Powerdevil: dim disabled, profile brightness disabled, auto-suspend OFF."
	@echo "  (kde-suspend power-suspend.sh handles idle/lid/AC-unplug → suspend-then-hibernate)"
	@echo ""

uninstall-powerdevil-conf:
	@echo "==> Reverting powerdevil display settings..."
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key DimDisplayWhenIdle true
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key UseProfileSpecificDisplayBrightness true
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key DimDisplayWhenIdle true
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key UseProfileSpecificDisplayBrightness true
	kwriteconfig6 --file powerdevilrc --group "AC" --group "Display" --key DimDisplayIdleTimeoutSec --delete
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "Display" --key DimDisplayIdleTimeoutSec --delete
	@echo "==> Restoring powerdevil auto-suspend to defaults..."
	kwriteconfig6 --file powerdevilrc --group "AC" --group "SuspendAndShutdown" --key AutoSuspendAction --delete
	kwriteconfig6 --file powerdevilrc --group "Battery" --group "SuspendAndShutdown" --key AutoSuspendAction --delete
	kwriteconfig6 --file powerdevilrc --group "LowBattery" --group "SuspendAndShutdown" --key AutoSuspendAction --delete
	systemctl --user restart plasma-powerdevil
	@echo ""
	@echo "  Powerdevil: display settings restored to defaults."
	@echo ""

# ── plasmashell respawn drop-in (no sudo) ────────────────────────────
# KWin has been seen to abort in its QDBusConnection thread ~30s after a s2idle
# resume; kwin_wayland_wrapper respawns it, so windows survive — but plasmashell
# exits *cleanly* (status 0) when its Wayland/D-Bus connection drops, and
# upstream's Restart=on-failure does not cover a clean exit. The panel and
# desktop then stay gone and the session looks half-restored after resume.
PLASMASHELL_DROPIN_DIR := $(SYSTEMD_DIR)/plasma-plasmashell.service.d

install-plasmashell-respawn:
	@echo "==> Installing plasmashell respawn drop-in..."
	mkdir -p $(PLASMASHELL_DROPIN_DIR)
	install -m 644 systemd/plasma-plasmashell-respawn.conf \
	    $(PLASMASHELL_DROPIN_DIR)/kde-suspend-respawn.conf
	systemctl --user daemon-reload
	@echo ""
	@echo "  plasmashell now restarts on any exit (Restart=always, max 5/60s)."
	@echo "  Panel/desktop come back by themselves if KWin crashes on resume."
	@echo ""

uninstall-plasmashell-respawn:
	@echo "==> Removing plasmashell respawn drop-in..."
	rm -f $(PLASMASHELL_DROPIN_DIR)/kde-suspend-respawn.conf
	-rmdir $(PLASMASHELL_DROPIN_DIR) 2>/dev/null || true
	systemctl --user daemon-reload
	@echo ""
	@echo "  plasmashell restart policy back to upstream (Restart=on-failure)."
	@echo ""

# ── KWin automatic brightness curve (needs sudo for iio-sensor-proxy) ─
# Curve: [lux@0%, lux@20%, lux@40%, lux@60%, lux@80%, lux@100%]
#
# Pairs with install-powerdevil-conf: powerdevil dim MUST be disabled via
# DimDisplayWhenIdle=false or dim and KWin auto-brightness fight each other
# (and the dim re-apply loop breaks touch window drags — see above).
# Verified safe together: auto-brightness applies brightness directly and
# does NOT go through the output-reconfiguration path that warps the cursor.
#
# iio-sensor-proxy is stopped during the edit because KWin rewrites
# kwinoutputconfig.json whenever ambient brightness changes, which would
# clobber this edit before the next login loads it.
#
# Curve semantics (KWin AutoBrightnessCurve::sample): 6 points are the lux
# values at 0/20/40/60/80/100% brightness, linear in between. Any lux at or
# below the FIRST point yields 0% — on this panel 0% backlight looks OFF.
# The first point is negative on purpose: a fully covered sensor (0 lux)
# then lands mid-segment and gives a ~5% floor instead of a black screen
# (0 lux → 33.3/133.3 × 20% = 5%).
#   0 lux → 5%   50 → 12.5%   100 → 20%   300 → 30%   500 → 40%
#   2000 → 60%   10000 → 80%   50000+ → 100%
# NOTE: manually changing brightness while auto-brightness is on makes KWin
# "learn" and rewrite this curve (AutoBrightnessCurve::adjust). Re-run
# `make install-kwin-brightness-conf` to reset a drifted curve.
BRIGHTNESS_CURVE := [-33.3, 100, 500, 2000, 10000, 50000]

install-kwin-brightness-conf:
	@echo "==> Calibrating KWin auto-brightness curve for eDP-1..."
	sudo systemctl stop iio-sensor-proxy
	python3 -c "import json; \
f='$(HOME)/.config/kwinoutputconfig.json'; \
data=json.load(open(f)); \
[disp.update({'autoBrightnessCurve': $(BRIGHTNESS_CURVE), 'automaticBrightness': True}) for item in data if 'data' in item for disp in item['data'] if disp.get('connectorName')=='eDP-1']; \
json.dump(data, open(f,'w'), indent=4)"
	@echo ""
	@echo "  eDP-1 curve: 0lux→5%  100→20%  500→40%  2000→60%  10000→80%  50000→100%"
	@echo "  (first point -33.3 keeps a ~5% floor at 0 lux instead of a black screen)"
	@echo "  iio-sensor-proxy stopped so KWin cannot overwrite this edit."
	@echo "  Re-login (or reboot) to load the curve, then re-enable the sensor:"
	@echo "      sudo systemctl start iio-sensor-proxy"
	@echo "  (a reboot re-enables it automatically)"
	@echo ""

uninstall-kwin-brightness-conf:
	@echo "==> Resetting KWin auto-brightness curve for eDP-1..."
	sudo systemctl stop iio-sensor-proxy
	python3 -c "import json; \
f='$(HOME)/.config/kwinoutputconfig.json'; \
data=json.load(open(f)); \
[disp.update({'autoBrightnessCurve': [0,0,0,0,0,0], 'automaticBrightness': False}) for item in data if 'data' in item for disp in item['data'] if disp.get('connectorName')=='eDP-1']; \
json.dump(data, open(f,'w'), indent=4)"
	qdbus6 org.kde.KWin /KWin reconfigure
	sudo systemctl start iio-sensor-proxy
	@echo ""
	@echo "  KWin: auto-brightness curve reset, automatic brightness disabled."
	@echo ""

# Disable KWin "Automatic brightness" (ALS-driven) for ALL outputs. On this
# panel the ambient light sensor intermittently reads 0 lux and KWin slams the
# backlight to minimum, so the default install ships with it OFF. KWin stores
# this in kwinoutputconfig.json (not a KConfig file), so we patch the JSON with
# jq. iio-sensor-proxy is stopped during the edit so KWin can't clobber it
# before the next login reloads it. Re-login (or reboot) to fully apply.
# To re-enable with a calibrated curve instead, run install-kwin-brightness-conf.
disable-auto-brightness:
	@echo "==> Disabling KWin automatic (ALS) brightness for all outputs..."
	-sudo systemctl stop iio-sensor-proxy
	@f="$(HOME)/.config/kwinoutputconfig.json"; \
	if [ -f "$$f" ]; then \
	  tmp=$$(mktemp); \
	  if jq '(.[].data[]?.automaticBrightness) = false' "$$f" > "$$tmp" && [ -s "$$tmp" ]; then \
	    cp -f "$$f" "$$f.kde-suspend.bak"; mv "$$tmp" "$$f"; \
	    echo "  automaticBrightness=false written ($$f, backup .kde-suspend.bak)"; \
	  else rm -f "$$tmp"; echo "  ERROR: jq patch failed, left $$f untouched" >&2; fi; \
	else echo "  $$f not found — KDE default applies"; fi
	-qdbus6 org.kde.KWin /KWin reconfigure
	-sudo systemctl start iio-sensor-proxy
	@echo "  Re-login (or reboot) to fully apply."

# ── Helpers ───────────────────────────────────────────────────────────
enable:
	systemctl --user enable --now kde-lid-suspend.service
	systemctl --user enable --now kde-focus-suspend.service
	systemctl --user enable --now kde-power-suspend.service

disable:
	-systemctl --user disable --now kde-lid-suspend.service
	-systemctl --user disable --now kde-focus-suspend.service
	-systemctl --user disable --now kde-power-suspend.service

status:
	@systemctl --user status kde-lid-suspend.service kde-focus-suspend.service \
	    kde-power-suspend.service --no-pager || true
	@echo ""
	@echo "Suspended PIDs (lid):"
	@cat $(RUNTIME_DIR)/kde-suspend/lid-stopped-pids   2>/dev/null || echo "  (none)"
	@echo "Suspended PIDs (focus):"
	@cat $(RUNTIME_DIR)/kde-suspend/focus-stopped-pids 2>/dev/null || echo "  (none)"
	@echo "Sleep hook WiFi state:"
	@cat /run/kde-suspend/wifi-state 2>/dev/null || echo "  (none)"
	@echo "Sleep hook BT state:"
	@cat /run/kde-suspend/bt-state   2>/dev/null || echo "  (none)"

resume-all:
	@echo "==> Resuming all suspended processes..."
	@if [ -f "$(RUNTIME_DIR)/kde-suspend/lid-stopped-pids" ]; then   \
		while read -r pid; do                                          \
			kill -CONT "$$pid" 2>/dev/null || true;                   \
		done < "$(RUNTIME_DIR)/kde-suspend/lid-stopped-pids";         \
	fi
	@if [ -f "$(RUNTIME_DIR)/kde-suspend/focus-stopped-pids" ]; then \
		while read -r pid; do                                          \
			kill -CONT "$$pid" 2>/dev/null || true;                   \
		done < "$(RUNTIME_DIR)/kde-suspend/focus-stopped-pids";       \
	fi
	@rm -rf "$(RUNTIME_DIR)/kde-suspend"

check-deps:
	@ok=true; \
	command -v gdbus       >/dev/null || { echo "MISSING: gdbus (glib2)";                    ok=false; }; \
	command -v pactl       >/dev/null || { echo "MISSING: pactl (libpulse)";                 ok=false; }; \
	command -v systemctl   >/dev/null || { echo "MISSING: systemctl (systemd)";              ok=false; }; \
	command -v udevadm     >/dev/null || { echo "MISSING: udevadm (systemd)";                ok=false; }; \
	command -v iptsd-systemd >/dev/null || { echo "MISSING: iptsd-systemd (iptsd)";          ok=false; }; \
	command -v jq          >/dev/null || { echo "MISSING: jq";                               ok=false; }; \
	command -v kscreen-doctor >/dev/null || { echo "MISSING: kscreen-doctor (libkscreen)";   ok=false; }; \
	if ! command -v kdotool >/dev/null && ! command -v xdotool >/dev/null && ! command -v wmctrl >/dev/null; then \
		echo "WARNING: kdotool/xdotool/wmctrl not found — falling back to /proc scan (less accurate)"; \
	fi; \
	if ! command -v nmcli >/dev/null && ! command -v rfkill >/dev/null; then \
		echo "MISSING: nmcli (NetworkManager) or rfkill (util-linux)";   ok=false; \
	fi; \
	if ! command -v bluetoothctl >/dev/null && ! command -v rfkill >/dev/null; then \
		echo "MISSING: bluetoothctl (bluez) or rfkill (util-linux)";      ok=false; \
	fi; \
	$$ok || { echo ""; echo "Install missing dependencies and retry."; exit 1; }
	@echo "==> All dependencies found."
