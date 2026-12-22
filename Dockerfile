FROM alpine:3.21
RUN apk add --no-cache curl iputils
WORKDIR /sentinel
COPY sentinel.sh ./
# Config is mounted at runtime (see docker-compose.yml). State and log
# live in /sentinel/state and /sentinel/sentinel.log — mount a volume
# over /sentinel/data and point SENTINEL_HOME there if you want them
# to survive container recreation.
ENV SENTINEL_HOME=/sentinel/data
RUN mkdir -p /sentinel/data
CMD ["sh", "sentinel.sh"]
