# syntax=docker/dockerfile:1

# ---------- Stage 1: build the React app ----------
# Node 26 is the Active LTS line (pinned exact version for repeatable builds).
FROM node:26.15.1-alpine AS build
WORKDIR /app

# Copy the dependency files first. Docker caches this layer while they do not change.
COPY app/package.json app/package-lock.json ./
RUN npm ci

# Copy the app source and create the production bundle in /app/dist.
COPY app/ ./
RUN npm run build

# ---------- Stage 2: serve the bundle with unprivileged nginx ----------
# This image runs as a non-root user ("nginx") and listens on port 8080.
FROM nginx/nginx-unprivileged:1.30.9

# SPA routing + /health endpoint (see nginx.conf).
COPY nginx.conf /etc/nginx/conf.d/default.conf

# Copy only the built static files from stage 1. Node and npm are not in this image.
COPY --from=build /app/dist /usr/share/nginx/html

EXPOSE 8080

# No USER line is needed: the base image already runs as non-root.
