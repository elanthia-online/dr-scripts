# frozen_string_literal: true

load_lic_class('theurgy.lic', 'TheurgyActions')

# TheurgyActions#kiss_altar's KNEEL and KISS patterns against verbatim game
# lines (R-17 puts kiss_altar in the default theurgy_whitelist, so every
# default run now sends them).
#
# Replayed against the game logs (2026-12-29):
# - KISS on a mat: every reply to `kiss prayer mat|tapestry|cloth` and `kiss rug`
#   in the game logs is "You bend forward to kiss <the mat>, a gesture of your humble
#   devotions to the gods."; no other form of that line exists.
# - KISS at an altar: no `kiss altar` command existed in the game logs; the
#   user-approved live capture (player log, 2026-12-30, Shard altar 8178)
#   logged "You bend forward to kiss a carved wooden altar, a gesture of your
#   humble devotions to the gods." kneeling, and the social "You kiss a carved
#   wooden altar!" standing. Only the devotion line counts as kissed.
# - Bare KNEEL: "You kneel down upon the ground." when standing; "Subservient
#   type, eh?  (You are already kneeling.)" when already kneeling; "You kneel."
#   when sitting (player log, 2026-12-09, after `sit`).
#   kiss_altar stands first (DRC.fix_standing, R-49), and the altar KNEEL
#   patterns match all three.
RSpec.describe TheurgyActions, '#kiss_altar' do
  # DRC.bput picks its reply as lich-5 does: '' when no line matches
  # (the timeout).
  include GameLineFeed

  # Player log, 2025-08-01
  mat_kneel = 'You humbly kneel in the center of the prayer tapestry.'
  mat_kiss = 'You bend forward to kiss a rainbow silk prayer tapestry appliqued with a dizzying myriad ' \
             'of fabrics and colors, a gesture of your humble devotions to the gods.'
  # player log, 2026-12-29 (KNEEL with no mat laid out)
  ground_kneel = 'You kneel down upon the ground.'
  # Player log, 2026-03-02
  already_kneeling = 'Subservient type, eh?  (You are already kneeling.)'
  # Player log, 2026-12-09 (KNEEL after `sit`)
  sitting_kneel = 'You kneel.'
  # Player log, 2026-12-30, Shard altar 8178 (kneeling)
  altar_kiss = 'You bend forward to kiss a carved wooden altar, a gesture of your humble devotions to the gods.'

  let(:sent) { [] }

  # Each command's first word => the game's reply to it.
  def run_kiss_altar(prayer_mat:, replies:)
    actions = described_class.allocate
    actions.instance_variable_set(:@data, { 'altar' => { 'id' => 1 } })
    actions.instance_variable_set(:@prayer_mat, prayer_mat)
    actions.instance_variable_set(:@mat_unrolled, !prayer_mat.nil?)
    allow(actions).to receive(:walk_to_altar_or_prayer_mat).and_return(true)
    allow(DRC).to receive(:fix_standing) { sent << { command: :fix_standing } }
    allow(DRC).to receive(:bput) do |command, *patterns|
      line = replies.fetch(command.split.first)
      sent << { command: command, line: line, matched: game_reply([line], patterns) }
      sent.last[:matched]
    end
    actions.kiss_altar
  end

  def sent_for(verb)
    sent.find { |call| call[:command].is_a?(String) && call[:command].split.first == verb }
  end

  context 'at the altar (no prayer mat)' do
    it 'kneels and kisses the altar when KNEEL kneels down upon the ground' do
      expect(run_kiss_altar(prayer_mat: nil, replies: { 'kneel' => ground_kneel, 'kiss' => altar_kiss })).to be(true)
      expect(sent_for('kneel')).to include(command: 'kneel', matched: 'You kneel down')
      expect(sent_for('kiss')).to include(command: 'kiss altar', matched: altar_kiss)
    end

    it 'matches the already-kneeling reply to KNEEL' do
      run_kiss_altar(prayer_mat: nil, replies: { 'kneel' => already_kneeling, 'kiss' => '' })
      expect(sent_for('kneel')).to include(command: 'kneel', matched: 'Subservient type')
    end

    it "matches KNEEL's reply when sitting, so it doesn't wait out bput's timeout" do
      run_kiss_altar(prayer_mat: nil, replies: { 'kneel' => sitting_kneel, 'kiss' => '' })
      expect(sent_for('kneel')).to include(command: 'kneel', matched: 'You kneel.')
    end

    # R-49: the bare KNEEL's reply depends on the posture ("You kneel."
    # when sitting); it stands first, as it does on a mat (kneel_at_worship_target?).
    it 'stands up before the bare KNEEL' do
      run_kiss_altar(prayer_mat: nil, replies: { 'kneel' => ground_kneel, 'kiss' => '' })
      commands = sent.map { |call| call[:command] }
      expect(commands.index(:fix_standing)).not_to be_nil
      expect(commands.index(:fix_standing)).to be < commands.index('kneel')
    end
  end

  context 'on a laid-out prayer mat' do
    it 'kneels on the mat and matches the KISS reply' do
      expect(run_kiss_altar(prayer_mat: 'prayer tapestry',
                            replies: { 'kneel' => mat_kneel, 'kiss' => mat_kiss })).to be(true)
      expect(sent_for('kneel')).to include(command: 'kneel prayer tapestry', matched: 'You humbly kneel')
      expect(sent_for('kiss')).to include(command: 'kiss prayer tapestry', matched: mat_kiss)
    end

    it 'stands up again after the KISS' do
      run_kiss_altar(prayer_mat: 'prayer tapestry', replies: { 'kneel' => mat_kneel, 'kiss' => mat_kiss })

      commands = sent.map { |call| call[:command] }
      expect(commands.last).to eq(:fix_standing)
      expect(commands.rindex(:fix_standing)).to be > commands.index('kiss prayer tapestry')
    end
  end
end
