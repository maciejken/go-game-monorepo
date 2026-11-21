import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { listUsers, type ListedUser } from '../services/api';

// Not translated and not linked from anywhere but the admin's footer, for the
// same reason as the reports page: the server answers 403 to everybody but
// the account named by ADMIN_USERNAME. Same cards, too — each one is a link,
// here to the person's profile.

function formatWhen(ms: number): string {
  return new Date(ms).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
}

function Users() {
  const [users, setUsers] = useState<ListedUser[] | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    listUsers()
      .then(setUsers)
      .catch((err: Error) => setError(err.message));
  }, []);

  if (error) {
    return (
      <div className="admin-page">
        <h2>{'Users'}</h2>
        <p className="error">{error}</p>
        <Link to="/">{'Back to games'}</Link>
      </div>
    );
  }

  if (!users) {
    return <div className="admin-page">{'Loading…'}</div>;
  }

  const suspended = users.filter((user) => user.suspendedAt !== null).length;

  return (
    <div className="admin-page">
      <h2>{'Users'}</h2>
      <p className="muted">
        {`${users.length} ${users.length === 1 ? 'user' : 'users'}${suspended > 0 ? `, ${suspended} suspended` : ''}.`}
      </p>

      <ul className="admin-cards">
        {users.map((user) => (
          <li key={user.id}>
            <Link to={`/profile/${user.id}`} className="admin-card">
              <span className="admin-card-head">
                <strong>{user.username}</strong>
                {user.suspendedAt !== null && <span className="admin-card-tag">{'Suspended'}</span>}
              </span>
              <span className="admin-card-meta">{`joined ${formatWhen(user.createdAt)}`}</span>
            </Link>
          </li>
        ))}
      </ul>

      <p className="admin-back">
        <Link to="/">{'Back to games'}</Link>
      </p>
    </div>
  );
}

export default Users;
