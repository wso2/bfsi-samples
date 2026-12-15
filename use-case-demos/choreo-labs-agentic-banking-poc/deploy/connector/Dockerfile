# syntax=docker/dockerfile:1
# The Context Engine's PostgreSQL integration (change data capture from a curated department database into the
# engine), built from the pinned Context Engine checkout. One image; each department runs it with its own settings file,
# which the setup step writes to /state once the engine has registered the source.
# Built with the same Ballerina as the POC services (one image to download); the package needs 2201.13.4 or later.
FROM ballerina/ballerina:2201.14.2 AS build
USER root
WORKDIR /src
COPY context-engine/integrations/ballerina/ /src/
# Ballerina Central downloads are shared across builds (cache mount) and retried: slow networks time them out.
RUN --mount=type=cache,target=/root/.ballerina/repositories cd database.postgresql && for i in 1 2 3 4; do bal build && break; echo "bal build failed, retrying ($i)"; sleep 10; done && mv target/bin/*.jar /connector.jar

FROM eclipse-temurin:25-jre
COPY --from=build /connector.jar /app/connector.jar
WORKDIR /state
ENTRYPOINT ["sh", "-c", "until [ -f /state/${DEPT}-connector.toml ]; do echo waiting for the ${DEPT} source; sleep 3; done; BAL_CONFIG_FILES=/state/${DEPT}-connector.toml exec java -jar /app/connector.jar"]
