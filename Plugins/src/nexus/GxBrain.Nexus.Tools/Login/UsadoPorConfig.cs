namespace GxBrain.Nexus.Tools.Login
{
    /// <summary>Configuración del registro público "Usado por".</summary>
    public static class UsadoPorConfig
    {
        /// <summary>
        /// URL completa del Worker desplegado, terminada en /registrar
        /// (p. ej. "https://gxbrain-usado-por.TU-SUBDOMINIO.workers.dev/registrar"). Vacía = desactivado.
        /// Override local del fork (ver FORK_POLICY.md): desactivado para no enviar datos al worker del upstream.
        /// </summary>
        public const string ServiceUrl = "";

        /// <summary>Aviso que se muestra al usuario al iniciar sesión.</summary>
        public const string Aviso = "Al iniciar sesión, tu usuario de GitHub aparece en la lista pública de usuarios de GxBrain.";
    }
}
