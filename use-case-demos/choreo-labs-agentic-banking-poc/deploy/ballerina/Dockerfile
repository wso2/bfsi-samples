# syntax=docker/dockerfile:1
# One image recipe for the Ballerina services (bank, workflows, agent): build the package in SRC with the
# Ballerina version it declares, then run its jar on a JRE. Configuration comes from the environment
# (run.sh renders an optional Config.toml template with it).
ARG BAL_VERSION=2201.14.2
ARG JRE=eclipse-temurin:25-jre
FROM ballerina/ballerina:${BAL_VERSION} AS build
ARG SRC
USER root
WORKDIR /src
COPY ${SRC}/ .
# Ballerina Central downloads are shared across builds (cache mount) and retried: slow networks time them out.
RUN --mount=type=cache,target=/root/.ballerina/repositories for i in 1 2 3 4; do bal build && break; echo "bal build failed, retrying ($i)"; sleep 10; done && mv target/bin/*.jar /app.jar

FROM ${JRE}
ARG SRC
WORKDIR /app
COPY --from=build /app.jar /app/app.jar
# The workflows service reads its pages from ui/ next to the jar.
COPY ${SRC}/ /app/src/
RUN if [ -d /app/src/ui ]; then mv /app/src/ui /app/ui; fi && rm -rf /app/src
COPY deploy/ballerina/run.sh /run.sh
ENTRYPOINT ["sh", "/run.sh"]
