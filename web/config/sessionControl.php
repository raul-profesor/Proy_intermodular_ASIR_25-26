<?php

<?php
// Configurar Redis como backend de sesiones
ini_set('session.save_handler', 'redis');
ini_set('session.save_path', 'tcp://redis:6379');

// Opcional: tiempo de vida de sesión (ej. 1 hora)
ini_set('session.gc_maxlifetime', 3600);

session_start();

if (!isset ($_SESSION["usuario"])){
    $_SESSION=[];
    session_destroy();
    header ("location:login.php");
    exit ();
}