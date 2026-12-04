# an agent's rm stays plain: its build trees would fill the trash, and trash-cli spins on a source deleted under it
agent-session || alias rm="trash -v"
