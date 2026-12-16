# Built by Choreo Agent Manager (Docker build): Ballerina 2201.14.2, the version Agent Builder uses, on Java 25.
# (Agent Manager's Ballerina buildpack pairs 2201.14 with Java 21, which cannot run it.)
FROM ballerina/ballerina:2201.14.2 AS build
USER root
WORKDIR /src
COPY . .
RUN bal build

FROM eclipse-temurin:25-jre
WORKDIR /app
COPY --from=build /src/target/bin/*.jar /app/agent.jar
USER 10014
EXPOSE 9090
# Settings at start: the default HTTP listener waits up to 300 s for a run (Ballerina's default answers 408 after 60 s;
# a run takes 1-2 minutes). Traces for Agent Manager: a Docker-built agent gets only AMP_OTEL_ENDPOINT and
# AMP_AGENT_API_KEY, so turn tracing on and point ballerinax/amp at them. Without them it runs without tracing.
CMD ["sh", "-c", "printf '[ballerina.http.defaultListenerConfig]\\ntimeout = 300.0\\n' > /tmp/app.toml; if [ -n \"$AMP_OTEL_ENDPOINT\" ]; then printf '\\n[ballerina.observe]\\ntracingEnabled = true\\ntracingProvider = \"amp\"\\n\\n[ballerinax.amp]\\notelEndpoint = \"%s\"\\napiKey = \"%s\"\\nserviceName = \"card-offer-agent\"\\n' \"$AMP_OTEL_ENDPOINT\" \"$AMP_AGENT_API_KEY\" >> /tmp/app.toml; fi; export BAL_CONFIG_FILES=/tmp/app.toml; exec java -jar /app/agent.jar"]
