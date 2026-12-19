FROM node:24-alpine

ENV NODE_ENV=production
# The container is run without compose, so the scheduler is enabled here.
ENV EXPIRY_SCHEDULER_ENABLED=true
WORKDIR /app

COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts

COPY server.js expiry_scheduler.js image_cleanup.js subscriber_portal.js portal_db.js agent_notifications.js sports_feed.js weather_feed.js predictions.js fun_challenges.js fun_domino.js fun_tawla.js ./
USER node
EXPOSE 3001
CMD ["node", "server.js"]