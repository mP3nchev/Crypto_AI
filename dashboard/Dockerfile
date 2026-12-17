FROM node:22-alpine AS builder
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund
COPY index.html *.config.* tsconfig.json ./
COPY src ./src
ARG VITE_SUPABASE_URL
ARG VITE_SUPABASE_ANON_KEY
RUN test -n "$VITE_SUPABASE_URL" && echo "$VITE_SUPABASE_ANON_KEY" | grep -q '^sb_publishable_' && npm run build
FROM nginxinc/nginx-unprivileged:stable-alpine
COPY site.conf /etc/nginx/conf.d/default.conf
COPY --from=builder /app/dist/ /usr/share/nginx/html/
EXPOSE 8080
