LIB_DIR     := $(HOME)/.local/lib/kde-suspend
SYSTEMD_DIR := $(HOME)/.config/systemd/user
RUNTIME_DIR := $(or $(XDG_RUNTIME_DIR),/run/user/$(shell id -u))

.PHONY: install uninstall enable disable status check-deps resume-all

# ── One-click install ─────────────────────────────────────────────
install: check-deps
	@echo "==> Installing scripts..."
	mkdir -p $(LIB_DIR)
	install -m 755 daemons/common.sh       $(LIB_DIR)/
	install -m 755 daemons/lid-suspend.sh  $(LIB_DIR)/
	install -m 755 daemons/focus-suspend.sh $(LIB_DIR)/
	@echo "==> Installing systemd services..."
	mkdir -p $(SYSTEMD_DIR)
	cp systemd/kde-lid-suspend.service   $(SYSTEMD_DIR)/
	cp systemd/kde-focus-suspend.service $(SYSTEMD_DIR)/
	systemctl --user daemon-reload
	@echo "==> Enabling & starting services..."
	systemctl --user enable --now kde-lid-suspend.service
	systemctl --user enable --now kde-focus-suspend.service
	@echo ""
	@echo "  kde-suspend installed.  Run 'make status' to verify."
	@echo ""

# ── One-click uninstall ───────────────────────────────────────────
uninstall: resume-all
	@echo "==> Stopping & disabling services..."
	-systemctl --user disable --now kde-lid-suspend.service  2>/dev/null
	-systemctl --user disable --now kde-focus-suspend.service 2>/dev/null
	@echo "==> Removing files..."
	rm -f  $(SYSTEMD_DIR)/kde-lid-suspend.service
	rm -f  $(SYSTEMD_DIR)/kde-focus-suspend.service
	rm -rf $(LIB_DIR)
	systemctl --user daemon-reload
	@echo ""
	@echo "  kde-suspend uninstalled."
	@echo ""

# ── Helpers ───────────────────────────────────────────────────────
enable:
	systemctl --user enable --now kde-lid-suspend.service
	systemctl --user enable --now kde-focus-suspend.service

disable:
	-systemctl --user disable --now kde-lid-suspend.service
	-systemctl --user disable --now kde-focus-suspend.service

status:
	@systemctl --user status kde-lid-suspend.service kde-focus-suspend.service --no-pager || true
	@echo ""
	@echo "Suspended PIDs (lid):"
	@cat $(RUNTIME_DIR)/kde-suspend/lid-stopped-pids   2>/dev/null || echo "  (none)"
	@echo "Suspended PIDs (focus):"
	@cat $(RUNTIME_DIR)/kde-suspend/focus-stopped-pids 2>/dev/null || echo "  (none)"

resume-all:
	@echo "==> Resuming all suspended processes..."
	@if [ -f "$(RUNTIME_DIR)/kde-suspend/lid-stopped-pids" ]; then   \
		while read -r pid; do                                          \
			kill -CONT "$$pid" 2>/dev/null || true;                     \
		done < "$(RUNTIME_DIR)/kde-suspend/lid-stopped-pids";          \
	fi
	@if [ -f "$(RUNTIME_DIR)/kde-suspend/focus-stopped-pids" ]; then \
		while read -r pid; do                                          \
			kill -CONT "$$pid" 2>/dev/null || true;                     \
		done < "$(RUNTIME_DIR)/kde-suspend/focus-stopped-pids";        \
	fi
	@rm -rf "$(RUNTIME_DIR)/kde-suspend"

check-deps:
	@ok=true; \
	command -v gdbus   >/dev/null || { echo "MISSING: gdbus (glib2)";        ok=false; }; \
	command -v pactl   >/dev/null || { echo "MISSING: pactl (libpulse)";     ok=false; }; \
	command -v systemctl >/dev/null || { echo "MISSING: systemctl (systemd)"; ok=false; }; \
	if ! command -v kdotool >/dev/null && ! command -v xdotool >/dev/null; then \
		echo "MISSING: kdotool or xdotool (window tracking)"; ok=false;         \
	fi; \
	$$ok || { echo ""; echo "Install missing dependencies and retry."; exit 1; }
	@echo "==> All dependencies found."
