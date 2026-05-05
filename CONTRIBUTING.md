# Cómo contribuir

Gracias por considerarlo. Reglas simples para mantener el repo sano.

## Antes de abrir un PR

1. **Abre un issue primero** si el cambio es grande (>100 líneas o cambia
   comportamiento existente). No quiero que pierdas tu tiempo si tengo una razón
   para no aceptarlo. Para fixes pequeños, manda el PR directamente.
2. **Asegúrate que `npm run build:all` pasa.** Sin warnings nuevos en TypeScript.
3. **Prueba en Studio.** Si tu cambio toca el plugin, instala el `.rbxmx`
   reconstruido y verifica que sigue funcionando lo básico (`studio_status`,
   `create_part`, `run_lua`).

## Cosas que probablemente acepto

- Bug fixes con repro claro.
- Nuevas tools que no se solapen con `run_lua`.
- Mejoras a la UI del plugin (siempre que no agreguen dependencias).
- Mejoras a docs, especialmente recetas y ejemplos.
- Soporte para más clientes MCP en docs/INSTALL.md.
- Mejoras de seguridad (rate limiting, validación de inputs, etc).

## Cosas que probablemente rechazo

- Dependencias adicionales a menos que sean estrictamente necesarias. El proyecto
  vive de tener pocas piezas.
- Reescritura cosmética del código.
- Tools que rompen el principio de "hace una cosa específica" (si necesitas algo
  general, usa `run_lua`).
- Cambios al protocolo del bridge sin mucha justificación. Romper compatibilidad
  con plugins instalados es costoso.
- Cualquier cosa que abra el bridge fuera de localhost por default.

## Estilo

- TypeScript: `strict` siempre. Sin `any` salvo en payloads de JSON externo donde
  no hay forma de tipar bien.
- Lua del plugin: 4 espacios, snake_case para variables locales, PascalCase para
  Handlers.
- Comentarios solo donde el "por qué" no sea obvio. No comentes lo que el código
  ya dice.
- Mensajes de commit imperativos en presente: "Add foo", "Fix bar", "Refactor
  baz". Inglés o español, lo que prefieras.

## Setup local

```bash
git clone https://github.com/PyroxSolution/mcp-roblox-studio.git
cd mcp-roblox-studio
npm install
npm run watch   # rebuild en cada cambio de TS
```

Para iterar en el plugin:

- Edita `plugin/src/MCPRobloxStudio.server.lua`.
- Corre `npm run build:plugin`.
- Copia el nuevo `.rbxmx` a tu carpeta de plugins de Studio (sobreescribir).
- Reinicia Studio.

Si vas a iterar mucho en el plugin, configurar Rojo te va a ahorrar tiempo:

```bash
rojo serve plugin/default.project.json
```

## Reportar bugs

Plantilla mental para issues:

1. **Qué esperabas que pasara.**
2. **Qué pasó realmente.** Stack traces o logs si aplica.
3. **Cómo reproducirlo.** Pasos numerados. Si requiere setup específico, descríbelo.
4. **Versiones:** Node, Roblox Studio, sistema operativo, cliente MCP.

## Preguntas

Para preguntas que no son bugs, usa GitHub Discussions si está habilitado, o un
issue con tag `question`.

## Conducta

Sé decente. No insultes. No spam. Sentido común.

---

Por [PyroxSolutions](https://github.com/PyroxSolution).
