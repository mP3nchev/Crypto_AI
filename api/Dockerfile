# The API. Build context: repository root.
FROM node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400 AS build
WORKDIR /app
COPY api/package.json api/package-lock.json api/tsconfig.json api/tsconfig.build.json ./
RUN npm ci --ignore-scripts --no-fund --no-audit
COPY api/src ./src
RUN npm run build && npm prune --omit=dev --ignore-scripts --no-fund --no-audit && find node_modules -name '*.md' -delete

FROM node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400
WORKDIR /app
ENV NODE_ENV=production
COPY --from=build /app/package.json ./
COPY --from=build /app/node_modules ./node_modules
COPY --from=build /app/dist ./dist
COPY api/tools ./tools
USER 1000:1000
EXPOSE 8080 8081
CMD ["node", "--max-old-space-size=96", "--max-semi-space-size=4", "--expose-gc", "dist/main.js"]
