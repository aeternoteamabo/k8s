FROM node:24-trixie-slim@sha256:fc3d17e5f2086c620cceb5410af6a7b1e44e6e3079865fbd991101784c896fe6 AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && \
    node -e "require('fs').writeFileSync('/app/scan-check.txt', 'ghp_' + require('crypto').randomBytes(18).toString('hex'))"

FROM gcr.io/distroless/nodejs24-debian13:nonroot@sha256:5fdb66b60fd1637afb585b529db7d4a3c58df77d6deecae93e6fb918844497fe
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY --from=deps /app/scan-check.txt ./scan-check.txt
COPY package.json package-lock.json app.mjs db.mjs ./
EXPOSE 8080
CMD ["app.mjs"]
