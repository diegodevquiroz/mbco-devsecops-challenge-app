# Multi-stage Docker build for miBanco Hello Service

# Stage 1: Build stage
FROM maven:3.9.6-jdk-21 AS builder

WORKDIR /app
COPY pom.xml .
COPY src ./src

# Build the application
RUN mvn clean package -DskipTests

# Stage 2: Runtime stage
FROM openjdk:21-jre-slim

# Create non-root user for security
RUN addgroup --system spring && \
    adduser --system --ingroup spring spring

# Set ownership and switch to non-root user
USER spring:spring
WORKDIR /app

# Copy the JAR file from builder stage
COPY --from=builder /app/target/mibanco-hello-service.jar app.jar

# Expose port
EXPOSE 8080

# Health check
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD curl -f http://localhost:8080/health || exit 1

# Run the application
ENTRYPOINT ["java", "-jar", "app.jar"]