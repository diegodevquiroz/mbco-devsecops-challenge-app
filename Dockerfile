# syntax=docker/dockerfile:1
# Imagen multi-stage del microservicio. Bases fijadas por digest (build reproducible).
# Las pruebas se ejecutan en el pipeline (job build) antes de construir la imagen.
# Dependabot actualiza los digests, pero no cambia de Java 21 LTS ni de Maven 3.9 (ver .github/dependabot.yml).

# --- Stage 1: build (Maven 3.9 + JDK 21) ---
FROM maven:3.9.16-eclipse-temurin-21@sha256:99e61abcff91a9b1333463bd8451fb18495d6eba9250ac66a338b518f8278320 AS build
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
# La capa de snapshot-dependencies se copia antes que la de application, para que los cambios en la aplicación no invaliden la cache de las dependencias.
COPY --from=build --chown=10001:10001 /workspace/target/extracted/spring-boot-loader/ ./
COPY --from=build --chown=10001:10001 /workspace/target/extracted/snapshot-dependencies/ ./
COPY --from=build --chown=10001:10001 /workspace/target/extracted/application/ ./

# Se ejecuta como usuario no root (10001) para cumplir con la política de seguridad de contenedores.
USER 10001:10001
# La aplicación escucha en el puerto 8080 (configurable con SPRING_BOOT_SERVER_PORT).
EXPOSE 8080

# La salud la verifican las probes de Kubernetes (/actuator/health/*), que ignoran HEALTHCHECK.
# checkov:skip=CKV_DOCKER_2:Kubernetes usa liveness/readiness probes; HEALTHCHECK no aplica en AKS.
ENTRYPOINT ["java", "-XX:MaxRAMPercentage=75", "org.springframework.boot.loader.launch.JarLauncher"]
