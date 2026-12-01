# Stage 1: Build React PWA frontend
FROM node:24-slim AS frontend-builder
WORKDIR /build/frontend
COPY frontend/package*.json ./
RUN npm install
COPY frontend/ ./
RUN npm run build

# Stage 2: Production backend + integrated frontend
FROM node:24-slim
WORKDIR /app

COPY backend/package*.json ./
RUN npm install --omit=dev

COPY backend/src ./src
COPY --from=frontend-builder /build/frontend/dist ./public

RUN mkdir -p /app/data

ENV NODE_ENV=production
ENV PORT=3000
ENV HOST=0.0.0.0
ENV DB_PATH=/app/data/messenger.db

EXPOSE 3000
CMD ["node", "src/server.js"]
