# miBanco Hello Service

Microservicio dummy tipo "Hello Mibanco" desarrollado en Java 21 con Spring Boot.

## Características

- Implementación de un endpoint básico `/` que devuelve "¡Hola Mibanco! Bienvenido al microservicio dummy."
- Endpoint de salud `/health` para monitoreo
- Build con Maven 3.9.x
- Imagen Docker multi-stage con mejores prácticas de seguridad
- Pruebas unitarias con JUnit 5
- Pipeline CI/CD con GitHub Actions basado en la plataforma DevSecOps empresarial

## Requisitos

- Java 21
- Maven 3.9.x
- Docker (para build local)

## Ejecución Local

### Build y ejecución local

```bash
# Build del proyecto
mvn clean package

# Ejecutar la aplicación
java -jar target/mibanco-hello-service.jar
```

### Ejecución de pruebas

```bash
# Ejecutar pruebas unitarias
mvn test

# Generar reporte de cobertura de código
mvn jacoco:report
```

## Estructura del Proyecto

```
app/
├── pom.xml                 # Archivo de configuración Maven
├── src/
│   ├── main/
│   │   ├── java/com/mibanco/
│   │   │   ├── Application.java     # Punto de entrada
│   │   │   └── HelloController.java # Controlador REST
│   │   └── resources/
│   │       └── application.properties  # Configuración de la aplicación
│   └── test/
│       └── java/com/mibanco/
│           └── HelloControllerTest.java # Pruebas unitarias
├── Dockerfile              # Dockerfile multi-stage
└── .github/workflows/ci-cd.yml # Pipeline CI/CD basado en DevSecOps Platform
```

## Endpoints

- `GET /` - Devuelve el mensaje de bienvenida
- `GET /health` - Verificación de salud del servicio

## Docker

### Build de la imagen

```bash
docker build -t mibanco-hello-service .
```

### Ejecución local con Docker

```bash
docker run -p 8080:8080 mibanco-hello-service
```

## Pipeline CI/CD

El pipeline ([.github/workflows/ci-cd.yml](.github/workflows/ci-cd.yml)) no contiene lógica propia: consume los reusable workflows de la plataforma [mbco-devsecops-challenge-workflows](https://github.com/diegodevquiroz/mbco-devsecops-challenge-workflows).

Se ejecuta en PRs a `main`, en pushes a `main`/`develop` y manualmente (`workflow_dispatch`).

| Fase | Workflow de la plataforma | Estado |
|---|---|---|
| 1. Build, tests y cobertura JaCoCo | `java-build.yml` | Activo |
| 2. SCA y detección de secretos | `security-scan.yml` / `pull-request.yml` | Pendiente |
| 3. Imagen Docker escaneada y push a ACR | `build-scan-push.yml` | Pendiente |
| 4. Despliegue y validación en AKS | `deploy-validate.yml` | Pendiente |

Mientras la plataforma no publique tags se referencia `@main`; al publicarse `v1.0.0` se cambiará a `@v1`.

## Pruebas Unitarias

El proyecto incluye pruebas unitarias para los endpoints principales:
- Prueba del endpoint `/` que verifica el mensaje correcto
- Prueba del endpoint `/health` que verifica respuesta OK

Las pruebas se ejecutan automáticamente durante el pipeline CI.