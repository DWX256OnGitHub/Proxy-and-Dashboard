# ========== 第一阶段：构建 Metacubexd 前端 ==========
# 前端构建跟随 Node.js LTS，避免固定旧版本导致上游 Nuxt 构建失败
FROM --platform=$BUILDPLATFORM node:lts-alpine AS frontend-builder

ARG METACUBEXD_VERSION
ENV PNPM_HOME="/pnpm"
ENV PATH="$PNPM_HOME:$PATH"
ENV HUSKY="0"
ENV NODE_OPTIONS="--max_old_space_size=4096"

WORKDIR /build

# 安装系统依赖
RUN apk update && apk add --no-cache git curl python3 make g++

# 克隆指定版本的 Metacubexd 源码
RUN echo "正在克隆 MetaCubeX/metacubexd 版本: ${METACUBEXD_VERSION}" \
    && git clone -b ${METACUBEXD_VERSION} --depth 1 https://github.com/MetaCubeX/metacubexd.git . \
    || (echo "克隆失败，尝试使用 main 分支..." && git clone --depth 1 https://github.com/MetaCubeX/metacubexd.git .)

# 使用仓库声明的 pnpm 版本安装依赖并构建静态资源（不依赖 Corepack，兼容 Node 26+）
RUN echo "安装依赖..." \
    && PNPM_SPEC="$(node -p 'require("./package.json").packageManager || "pnpm@latest"')" \
    && PNPM_SPEC="${PNPM_SPEC%%+*}" \
    && echo "使用包管理器: ${PNPM_SPEC}" \
    && npm install -g "${PNPM_SPEC}" \
    && pnpm install --frozen-lockfile --ignore-scripts \
    && echo "构建静态资源..." \
    && pnpm generate \
    && echo "构建完成。"

# ===== 🧩 新增：动态定位输出目录并统一到 /build/final =====
RUN echo "正在探测前端构建产物目录..." \
    && OUTPUT_DIR="" \
    && for candidate in ".output/public" "dist" "build" ".output" "public"; do \
         if [ -d "/build/$candidate" ] && [ -f "/build/$candidate/index.html" ]; then \
           OUTPUT_DIR="/build/$candidate"; \
           echo "✅ 找到输出目录: $OUTPUT_DIR"; \
           break; \
         fi \
       done \
    && if [ -z "$OUTPUT_DIR" ]; then \
         echo "❌ 未找到有效输出目录（包含 index.html）！"; \
         echo "当前 /build 目录结构如下：" && ls -la /build/; \
         exit 1; \
       fi \
    && mkdir -p /build/final \
    && cp -r "$OUTPUT_DIR"/* /build/final/ \
    && echo "已将所有静态文件复制到 /build/final"

# ========== 第二阶段：构建最终应用镜像 ==========
FROM caddy:alpine

ARG MI_VERSION
ARG METACUBEXD_VERSION
ARG TARGETARCH
# 将构建参数设置为环境变量，供运行时使用
ENV MI_VERSION=${MI_VERSION}
ENV METACUBEXD_VERSION=${METACUBEXD_VERSION}
ENV LOG_LEVEL="info"
ENV CLASH_SECRET=""
ENV SUBSCRIBE_NAME="default"
ENV SUBSCRIBE_URL=""

# 将版本信息固化为镜像标签（Config Labels）
LABEL org.opencontainers.image.title="mihomo" \
      org.opencontainers.image.version="${MI_VERSION}" \
      org.opencontainers.image.description="Mihomo with Metacubexd dashboard, powered by Caddy" \
      com.daitcl.mihomo.version="${MI_VERSION}" \
      com.daitcl.metacubexd.version="${METACUBEXD_VERSION}"

# 安装运行依赖
RUN apk update && apk add --no-cache libcap curl bash gettext coreutils tzdata \
    && rm -rf /var/cache/apk/*

# 下载并安装 Mihomo 核心
RUN mkdir -p /root/.config/mihomo \
    && case "${TARGETARCH}" in \
         amd64) MIHOMO_ARCH="amd64-compatible" ;; \
         arm64) MIHOMO_ARCH="arm64" ;; \
         *) echo "不支持的目标架构: ${TARGETARCH}" >&2; exit 1 ;; \
       esac \
    && curl -fL "https://github.com/MetaCubeX/mihomo/releases/download/${MI_VERSION}/mihomo-linux-${MIHOMO_ARCH}-${MI_VERSION}.gz" -o /tmp/mihomo.gz \
    && gunzip /tmp/mihomo.gz && mv /tmp/mihomo /usr/local/bin/mihomo \
    && chmod +x /usr/local/bin/mihomo \
    && setcap 'cap_net_bind_service=+ep' /usr/local/bin/mihomo

# ✅ 修改：从固定路径 /build/final/ 复制前端产物
WORKDIR /srv
COPY --from=frontend-builder /build/final/ ./

# 复制应用配置文件
COPY Caddyfile .
COPY config.yaml.template /app/config.yaml.template
COPY docker-entrypoint.sh /docker-entrypoint.sh
RUN chmod +x /docker-entrypoint.sh \
    && caddy fmt --overwrite /srv/Caddyfile

# 暴露端口
EXPOSE 7890 7891 7892 7893 7894 9090 8080

# 健康检查（检查Web服务）
HEALTHCHECK --interval=30s --timeout=10s --start-period=5s --retries=3 \
    CMD curl -f http://localhost:8080/ || exit 1

# 使用自定义入口点脚本
ENTRYPOINT ["/docker-entrypoint.sh"]
