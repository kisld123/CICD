#!/bin/bash
set -euo pipefail  
#严格模式开启 命令执行出错退出脚本，引用未定义的脚本退出脚本，将最后一个非0的退出码作为脚本退出码

APP_NAME="web"
CONTAINER_NAME="web"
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

log(){echo "[(data '+%F %T')] $*";}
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
if [ -n "${HARBOR_USER}" ] && [ -n "${HARNOR_PASS}" ]; then
	log "登录harbor..."
	echo "$HARBOR_PASS" | docker login "${HARBOR_URL}" -u "${HARBOR_USER}" --password-stdin
fi

# 3. 拉取镜像
log "拉取新镜像: ${IMAGE}"
docker pull "${IMAGE}"

# 4. 启动新容器
log "停止旧容器并启动新容器..."
docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
docker run -d \
	--name "${CONTAINER_NAME}" \
	--restart unless-stopped \
	-p "${HOST_PORT}:${CONTAINER_PORT}" \
	-e "TZ=Asia/Shanghai" \
	"${IMAGE}"
	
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
	docker logs --tail 100 "${CONTAINER_NAME}"  || true
	
	if [ -n "$PREV_IMAGE" ]; then
		log "开始回滚到： $PREV_IMAGE"
		docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
		docker run -d \
			--name "$CONTAINER_NAME" \
			--restart unless-stopped \
			-p "$HOST_PORT:$CONTAINER_PORT" \
			-e "TZ=Asia/Shanghai" \
			"$PREV_IMAGE"
		log "回滚成功"
	else	
		log "无上一版本可回滚，容器保持停止状态"
	fi
	exit 1
fi	
	
# 7. 成功： 记录版本、清理旧镜像
echo "$IMAGE" > "$LAST_IMAGE_FILE"
if [ -n "$PREV_IMAGE" ] && [ "$PREV_IMAGE" != "$IMAGE" ]; then
	log "清理旧镜像： $PREV_IMAGE"
	docker rmi "$PREV_IMAGE" >/dev/null 2>&1 || true
fi

log "部署成功： $IMAGE"
