import { render, screen } from '@testing-library/react';
import userEvent from '@testing-library/user-event';
import App from './App.jsx';

describe('App', () => {
  it('shows the title and the empty state', () => {
    render(<App />);

    expect(screen.getByRole('heading', { name: 'React CI/CD Demo' })).toBeInTheDocument();
    expect(screen.getByText('No notes yet.')).toBeInTheDocument();
  });

  it('increases the counter when the button is clicked', async () => {
    const user = userEvent.setup();
    render(<App />);

    expect(screen.getByTestId('count')).toHaveTextContent('0');
    await user.click(screen.getByRole('button', { name: 'Click me' }));
    await user.click(screen.getByRole('button', { name: 'Click me' }));

    expect(screen.getByTestId('count')).toHaveTextContent('2');
  });

  it('adds a note and clears the input', async () => {
    const user = userEvent.setup();
    render(<App />);

    const input = screen.getByLabelText('New note');
    await user.type(input, '  Deploy to EKS  ');
    await user.click(screen.getByRole('button', { name: 'Add note' }));

    expect(screen.getByText('Deploy to EKS')).toBeInTheDocument();
    expect(screen.queryByText('No notes yet.')).not.toBeInTheDocument();
    expect(input).toHaveValue('');
  });

  it('ignores empty notes', async () => {
    const user = userEvent.setup();
    render(<App />);

    await user.type(screen.getByLabelText('New note'), '   ');
    await user.click(screen.getByRole('button', { name: 'Add note' }));

    expect(screen.getByText('No notes yet.')).toBeInTheDocument();
  });

  it('deletes one note and keeps the others', async () => {
    const user = userEvent.setup();
    render(<App />);

    const input = screen.getByLabelText('New note');
    await user.type(input, 'First note');
    await user.click(screen.getByRole('button', { name: 'Add note' }));
    await user.type(input, 'Second note');
    await user.click(screen.getByRole('button', { name: 'Add note' }));

    await user.click(screen.getByRole('button', { name: 'Delete First note' }));

    expect(screen.queryByText('First note')).not.toBeInTheDocument();
    expect(screen.getByText('Second note')).toBeInTheDocument();
  });
});
