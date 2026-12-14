# The AgentSwitch push relay: node and its own few files, nothing else (docs/push-v0.md §3).
FROM node:24-alpine
WORKDIR /relay
COPY package.json ./
COPY src ./src
ENV NODE_ENV=production HOST=0.0.0.0 PORT=8787 STATE_DIR=/state
RUN mkdir -p /state && chown node:node /state
USER node
EXPOSE 8787
CMD ["node", "src/main.ts"]
