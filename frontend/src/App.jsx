import { AuthProvider } from './auth/AuthContext.jsx';
import DiaryApp from './DiaryApp.jsx';

function App() {
  return (
    <AuthProvider>
      <DiaryApp />
    </AuthProvider>
  );
}

export default App;
