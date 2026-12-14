# The AgentSwitch push relay: node and its own few files, nothing else (docs/push-v0.md §3).
FROM node:24-alpine
WORKDIR /relay
COPY package.json ./
COPY src ./src
ENV NODE_ENV=production HOST=0.0.0.0 PORT=8787 STATE_DIR=/state
# The relay may run as the server's own user (deploy/: RELAY_UID), to read the key files kept 600 there: the revocations'
# folder is anyone's, as /tmp is.
RUN mkdir -p /state && chown node:node /state && chmod 1777 /state
USER node
EXPOSE 8787
CMD ["node", "src/main.ts"]
