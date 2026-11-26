import { createRoot } from 'react-dom/client'
import App from './App'
import { DraftProvider } from './draft'
import './tokens.css'

createRoot(document.getElementById('root')!).render(<DraftProvider><App /></DraftProvider>)

