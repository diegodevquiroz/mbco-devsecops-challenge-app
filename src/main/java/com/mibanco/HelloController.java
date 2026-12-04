package com.mibanco;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class HelloController {

    @GetMapping("/")
    public String hello() {
        return "¡Hola Mibanco! Bienvenido al microservicio dummy.";
    }

    @GetMapping("/health")
    public String health() {
        return "OK";
    }
}