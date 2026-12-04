package com.mibanco;

import org.junit.jupiter.api.Test;
import org.springframework.boot.test.context.SpringBootTest;
import static org.assertj.core.api.Assertions.assertThat;

@SpringBootTest
class ApplicationTest {

    @Test
    void contextLoads() {
        // This test ensures the Spring Boot application context loads correctly
        // The @SpringBootTest annotation already verifies that the application context can be loaded
        // We can add more specific assertions here if needed
        
        // Example of a more specific assertion (uncomment if needed):
        // assertThat(applicationContext).isNotNull();
    }
}