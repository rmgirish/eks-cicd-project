import { useRef, useState } from 'react';
import './App.css';

/**
 * Small demo app used to show the CI/CD pipeline.
 * It has two simple pieces of state: a click counter and a list of notes.
 */
export default function App() {
  const [count, setCount] = useState(0);
  const [notes, setNotes] = useState([]);
  const [text, setText] = useState('');
  // A ref gives each note a stable unique id for React keys.
  const nextId = useRef(1);

  function handleAddNote(event) {
    event.preventDefault();
    const trimmed = text.trim();
    // Ignore empty or whitespace-only notes.
    if (!trimmed) {
      return;
    }
    setNotes((current) => [...current, { id: nextId.current++, text: trimmed }]);
    setText('');
  }

  function handleRemoveNote(id) {
    setNotes((current) => current.filter((note) => note.id !== id));
  }

  return (
    <main className="card">
      <p className="eyebrow">Jenkins · Docker · Amazon EKS</p>
      <h1>React CI/CD Demo</h1>
      <p className="lead">
        This page is built, tested, scanned, and deployed by an automated pipeline.
      </p>

      <section className="section">
        <div className="counter-row">
          <span>Button clicks</span>
          <span className="count" data-testid="count">
            {count}
          </span>
        </div>
        <button type="button" onClick={() => setCount((c) => c + 1)}>
          Click me
        </button>
      </section>

      <section className="section">
        <form className="note-form" onSubmit={handleAddNote}>
          <input
            aria-label="New note"
            placeholder="Write a note"
            value={text}
            onChange={(event) => setText(event.target.value)}
          />
          <button type="submit">Add note</button>
        </form>

        {notes.length === 0 ? (
          <p className="empty">No notes yet.</p>
        ) : (
          <ul className="notes">
            {notes.map((note) => (
              <li key={note.id}>
                <span>{note.text}</span>
                <button
                  type="button"
                  className="link"
                  aria-label={`Delete ${note.text}`}
                  onClick={() => handleRemoveNote(note.id)}
                >
                  Delete
                </button>
              </li>
            ))}
          </ul>
        )}
      </section>
    </main>
  );
}
