# Use the portable release's own per-program object lists. Keep the targets
# separate until each one's globals have been localized (see link-clients.sh).
.PHONY: iec-clients
iec-clients: $(LIBCOMPAT) libssh.a $(SSHOBJS) $(SCP_OBJS) $(SFTP_OBJS) \
             $(SSHKEYGEN_OBJS) $(SSHAGENT_OBJS) $(SSHADD_OBJS) $(SSHKEYSCAN_OBJS)
	@printf '%s\n' 'ssh $(SSHOBJS)' 'scp $(SCP_OBJS)' 'sftp $(SFTP_OBJS)' \
	    'ssh-keygen $(SSHKEYGEN_OBJS)' 'ssh-agent $(SSHAGENT_OBJS)' \
	    'ssh-add $(SSHADD_OBJS)' 'ssh-keyscan $(SSHKEYSCAN_OBJS)' > iec-clients.list
