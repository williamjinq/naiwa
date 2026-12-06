FROM node:22-slim

WORKDIR /app
COPY package.json ./
RUN npm install --omit=dev=false
COPY tsconfig.json ./
COPY src ./src
RUN npm run build && npm prune --omit=dev

ENV PORT=8787
ENV NAIWA_DATA_DIR=/data
VOLUME ["/data"]
EXPOSE 8787

CMD ["node", "dist/index.js"]
