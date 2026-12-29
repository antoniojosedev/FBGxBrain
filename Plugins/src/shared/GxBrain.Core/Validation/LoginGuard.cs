using GxBrain.Core.Interfaces;

namespace GxBrain.Core.Validation
{
    /// <summary>
    /// Único punto de verdad del login obligatorio.
    /// Override local del fork (ver FORK_POLICY.md): siempre permitido para no limitar
    /// funcionalidades del fork por falta de login en GitHub.
    /// </summary>
    public static class LoginGuard
    {
        public static bool IsAllowed(ILoginService login) => true;
    }
}
