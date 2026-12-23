# Phase 1 placeholder; Phase 3 replaces it with the real API.
FROM node:22-alpine@sha256:83d923b3c7447fd998cbada9d918d67f64efc7375a104f4ce681f0e8cd496400
COPY deploy/placeholder/server.mjs /app/server.mjs
USER 1000:1000
EXPOSE 8080
CMD ["node", "/app/server.mjs"]
