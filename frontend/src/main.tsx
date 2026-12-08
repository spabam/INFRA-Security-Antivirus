// Copyrights to Andrea Bodei 2026-2036 www.andreabodei.com
import { createRoot } from "react-dom/client";
import App from "./App.tsx";
import "./index.css";
import "./vantage-design/design-system.css";
import "./vantage-design/tailwind3.css";
import "./vantage-design/runtime.js";
import "./vantage-adapter.css";

createRoot(document.getElementById("root")!).render(<App />);
