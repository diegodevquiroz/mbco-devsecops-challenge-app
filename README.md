# miBanco Hello Service

Microservicio dummy tipo "Hello Mibanco" desarrollado en Java 21 con Spring Boot.

## Características

- Implementación de un endpoint básico `/` que devuelve "¡Hola Mibanco! Bienvenido al microservicio dummy."
- Endpoint de salud `/health` para monitoreo
- Build con Maven 3.9.x
- Imagen Docker multi-stage con mejores prácticas de seguridad
- Pruebas unitarias con JUnit 5
- Pipeline CI/CD con GitHub Actions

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
└── README.md               # Este archivo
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

El pipeline está configurado para:
1. Build del proyecto con Maven
2. Ejecución de pruebas unitarias
3. Generación de reporte de cobertura de código
4. Construcción y publicación de la imagen Docker en ACR
5. Despliegue en AKS (configuración opcional)

## Pruebas Unitarias

El proyecto incluye pruebas unitarias para los endpoints principales:
- Prueba del endpoint `/` que verifica el mensaje correcto
- Prueba del endpoint `/health` que verifica respuesta OK

Las pruebas se ejecutan automáticamente durante el pipeline CI.