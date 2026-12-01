SHELL := /bin/bash

SSH_HOST ?= kodex_ems
REMOTE_DIR ?= /var/www/html/uploader
APP_NAME ?= uploader-api
APP_PORT ?= 8791

.PHONY: help build deploy rollback push-env logs status

help:
	@echo "Targets: build deploy rollback push-env logs status"

build:
	cd "$(CURDIR)" && npm ci && npm test
	@mkdir -p "$(CURDIR)/dist"
	@timestamp=$$(date -u +%Y%m%d%H%M%S); archive="$(CURDIR)/dist/uploader-$${timestamp}.tar.gz"; \
	tar -czf "$$archive" --exclude='.env' --exclude='node_modules' --exclude='test' --exclude='scripts' --exclude='.git' --exclude='*.md' src package.json package-lock.json ecosystem.config.cjs; \
	echo "$$timestamp" > "$(CURDIR)/dist/.last_timestamp"; echo "Built $$archive"

deploy: build
	@timestamp=$$(cat "$(CURDIR)/dist/.last_timestamp"); archive="$(CURDIR)/dist/uploader-$${timestamp}.tar.gz"; \
	scp "$$archive" "$(SSH_HOST):/tmp/uploader-$${timestamp}.tar.gz" && \
	ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; set -e; timestamp=$$timestamp; mkdir -p '$(REMOTE_DIR)/releases'; release='$(REMOTE_DIR)/releases/'$$timestamp; mkdir -p \"\$$release\"; tar -xzf '/tmp/uploader-'$$timestamp'.tar.gz' -C \"\$$release\"; rm -f '/tmp/uploader-'$$timestamp'.tar.gz'; cd \"\$$release\" && npm ci --omit=dev; ln -sfn \"\$$release\" '$(REMOTE_DIR)/.current.tmp'; mv -Tf '$(REMOTE_DIR)/.current.tmp' '$(REMOTE_DIR)/current'; /usr/local/bin/pm2 startOrReload '$(REMOTE_DIR)/current/ecosystem.config.cjs' --env production; /usr/local/bin/pm2 save; ls -1 '$(REMOTE_DIR)/releases' | sort -r | tail -n +6 | while read old; do rm -r -- '$(REMOTE_DIR)/releases/'\"\$$old\"; done"; \
	ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; set -e; for i in 1 2 3 4 5 6 7 8 9 10; do if /usr/bin/curl -fsS 'http://127.0.0.1:$(APP_PORT)/api/health' >/dev/null; then exit 0; fi; /usr/bin/sleep 1; done; echo 'Uploader health check failed' >&2; exit 1"

rollback:
	ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; set -e; previous=$$(ls -1 '$(REMOTE_DIR)/releases' | sort -r | sed -n '2p'); test -n \"$$previous\"; ln -sfn '$(REMOTE_DIR)/releases/'$$previous '$(REMOTE_DIR)/.current.tmp'; mv -Tf '$(REMOTE_DIR)/.current.tmp' '$(REMOTE_DIR)/current'; /usr/local/bin/pm2 startOrReload '$(REMOTE_DIR)/current/ecosystem.config.cjs' --env production; /usr/local/bin/pm2 save"

push-env:
	@read -r -p "Merge LARAVEL_API_BASE_URL into $(REMOTE_DIR)/shared/.env on $(SSH_HOST)? [y/N] " answer; case "$$answer" in y|Y|yes|YES) ;; *) echo "Cancelled"; exit 1;; esac
	@value=$$(sed -n 's/^LARAVEL_API_BASE_URL=//p' "$(CURDIR)/.env.example" | tail -n 1); \
	case "$$value" in https://*) ;; *) echo "LARAVEL_API_BASE_URL must use HTTPS" >&2; exit 1;; esac; \
	printf '%s\n' "$$value" | ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; set -e; file='$(REMOTE_DIR)/shared/.env'; tmp=\$$file.tmp; test -f \$$file; IFS= read -r value; awk -v value=\"\$$value\" 'BEGIN { found=0 } /^LARAVEL_API_BASE_URL=/ { print \"LARAVEL_API_BASE_URL=\" value; found=1; next } { print } END { if (!found) print \"LARAVEL_API_BASE_URL=\" value }' \$$file > \$$tmp; chmod 600 \$$tmp; mv \$$tmp \$$file"

logs:
	ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; /usr/local/bin/pm2 logs $(APP_NAME) --lines 100"

status:
	ssh "$(SSH_HOST)" "export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:\$$PATH; /usr/local/bin/pm2 describe $(APP_NAME); /usr/bin/curl -fsS 'http://127.0.0.1:$(APP_PORT)/api/health'"
