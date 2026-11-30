#!/bin/bash
set -euo pipefail  
#严格模式开启 命令执行出错退出脚本，引用未定义的脚本退出脚本，将最后一个非0的退出码作为脚本退出码

APP_NAME="web"
CONTAINER_NAME="web"
NEW_CONTAINER_NAME="${CONTAINER_NAME}_new"
HOST_PORT="8080"
CONTAINER_PORT="8080"
HEALTH_PATH="/health"
HEALTH_TRIES=5
HEALTH_INTERVAL=3

HARBOR_URL="harbor.com"
HARBOR_USER="${HARBOR_USER:-}"
HARBOR_PASS="${HARBOR_PASS:-}" 
 
STATE_DIR="/opt/web"
LAST_IMAGE_FILE="${STATE_DIR}/.last_image" 

IMAGE="${1:?用法 $0 $HARBOR_URL/cicd/}"

log(){ echo "[$(date '+%F %T')] $*"; }
mkdir -p "$STATE_DIR"

# 1. 记录当前镜像
PREV_IMAGE=""
if docker inspect "${CONTAINER_NAME}" >/dev/null 2>&1; then
	PREV_IMAGE=$(docker inspect -f '{{.Config.Image}}' "${CONTAINER_NAME}")
	log "当前版本： ${PREV_IMAGE}"
else
	log "首次部署，无旧容器"
fi

# 2. 登录harbor
if [ -n "${HARBOR_USER}" ] && [ -n "${HARBOR_PASS}" ]; then
	log "登录harbor..."
	echo "$HARBOR_PASS" | docker login "${HARBOR_URL}" -u "${HARBOR_USER}" --password-stdin
fi

# 3. 拉取镜像
log "拉取新镜像: ${IMAGE}"
docker pull "${IMAGE}"

# 4. 启动新容器
log "停止旧容器并启动新容器..."
docker stop "${CONTAINER_NAME}" >/dev/null 2>&1 || true
if ! docker run -d \
		--name "${NEW_CONTAINER_NAME}" \
		--restart unless-stopped \
		-p "${HOST_PORT}:${CONTAINER_PORT}" \
		-e "TZ=Asia/Shanghai" \
		"${IMAGE}"; then
	log "x启动新容器失败"
	docker rm -f "$NEW_CONTAINER_NAME" >/dev/null 2>&1 || true
	
	if [ -n "$PREV_IMAGE" ]; then
		log "开始回滚：启动旧容器 $CONTAINER_NAME"
		if docker start "$CONTAINER_NAME" >/dev/null 2>&1; then
			log "回滚成功！"
			exit 1
		else
			log "回滚失败，服务不可用，请求人工介入！"
			exit 2
		fi
	else
		log "无上古版本可回滚"
		exit 1
	fi
fi
# 5. 健康检查
log "健康检查 http://127.0.0.1:${HOST_PORT}${HEALTH_PATH}"
HEALTHY=0
for i in $(seq 1 "${HEALTH_TRIES}"); do
	if curl -fsS --max-time 3 "http://127.0.0.1:${HOST_PORT}${HEALTH_PATH}" >/dev/null 2>&1; then
		HEALTHY=1
		log "健康检查通过（第${i}次）"
		break
	fi
	log "第${i}次健康检查不通过，${HEALTH_INTERVAL}秒后重试..."
	sleep "${HEALTH_INTERVAL}"
done

# 6.失败回滚
if [ "$HEALTHY" -ne 1 ]; then
	log "X健康检查失败"
	docker logs --tail 100 "$NEW_CONTAINER_NAME"  2>&1|| true
	
	docker rm -f "$NEW_CONTAINER_NAME" >/dev/null 2>&1 || true
	
	if [ -n "$PREV_IMAGE" ]; then
		log "开始回滚：启动旧容器 $CONTAINER_NAME(镜像：$PREV_IMAGE)"
		if docker start "$CONTAINER_NAME" >/dev/null 2>&1; then
			log "回滚成功！"
		else
			log "回滚失败，服务不可用，请求人工介入！"
			docker ps -a
			docker logs --tail 100 "$CONTAINER_NAME" || true
			exit 2
		fi
	else
		log "无上个版本可回滚，服务保持停止状态"
	fi
	exit 1
fi

# 7. 成功： 记录版本、删除旧容器，新容器名称变更，清理旧镜像
echo "$IMAGE" > "$LAST_IMAGE_FILE"

if [ -n "$PREV_IMAGE" ]; then
	log "清理旧容器：$CONTAINER_NAME"
	docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
fi

log "新容器重命名 $NEW_CONTAINER_NAME  ->  $CONTAINER_NAME"
docker rename "$NEW_CONTAINER_NAME" "$CONTAINER_NAME"


if [ -n "$PREV_IMAGE" ] && [ "$PREV_IMAGE" != "$IMAGE" ]; then
	log "清理旧镜像： $PREV_IMAGE"
	docker rmi "$PREV_IMAGE" >/dev/null 2>&1 || true
fi

log "部署成功： $IMAGE"
