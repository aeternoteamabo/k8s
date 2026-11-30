FROM node:24-alpine
WORKDIR /app
COPY app.mjs .
USER node
EXPOSE 8080
CMD ["node", "app.mjs"]
