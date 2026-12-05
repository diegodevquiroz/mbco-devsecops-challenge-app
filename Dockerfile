# syntax=docker/dockerfile:1
# Imagen multi-stage del microservicio. Bases fijadas por digest (build reproducible).
# Las pruebas se ejecutan en el pipeline (java-build) antes de construir la imagen.

# --- Stage 1: build (Maven 3.9 + JDK 21) ---
FROM maven:3.10.0-eclipse-temurin-27@sha256:a83dca2f65c72ace081f55a63231adbd6d88741caa4fdc68f7d5c9e450d1070c AS build
WORKDIR /workspace

# Dependencias primero: esta capa se reutiliza mientras pom.xml no cambie.
COPY pom.xml .
RUN mvn -B -ntp dependency:go-offline

COPY src ./src
RUN mvn -B -ntp -o package -DskipTests \
 && java -Djarmode=tools -jar target/mibanco-hello-service.jar extract --layers --launcher --destination target/extracted

# --- Stage 2: runtime (solo JRE 21, sin Maven ni código fuente) ---
# Ubuntu Noble en lugar de Alpine: al fijar la base, Alpine tenía CVE HIGH corregibles en busybox/openssl que bloqueaban el gate.
FROM eclipse-temurin:21-jre-noble@sha256:d8c4be3c3bfbb003cf84ce7ad32dd73533cee8f21bd8a0a1f9a38eaddcdfd443

RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app
WORKDIR /app

# Capas de Spring Boot ordenadas de menor a mayor frecuencia de cambio.
COPY --from=build --chown=10001:10001 /workspace/target/extracted/dependencies/ ./
COPY --from=build --chown=10001:10001 /workspace/target/extracted/spring-boot-loader/ ./
COPY --from=build --chown=10001:10001 /workspace/target/extracted/snapshot-dependencies/ ./
COPY --from=build --chown=10001:10001 /workspace/target/extracted/application/ ./

USER 10001:10001
EXPOSE 8080

# La salud la verifican las probes de Kubernetes (/actuator/health/*), que ignoran HEALTHCHECK.
# checkov:skip=CKV_DOCKER_2:Kubernetes usa liveness/readiness probes; HEALTHCHECK no aplica en AKS.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "org.springframework.boot.loader.launch.JarLauncher"]
