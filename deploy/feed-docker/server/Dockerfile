FROM node:22-slim

ENV NODE_ENV=production
WORKDIR /app

COPY package.json ./
COPY src ./src

RUN mkdir -p /data && chown -R node:node /app /data
USER node

EXPOSE 8787
CMD ["node", "src/server.mjs"]
