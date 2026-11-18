'use strict';
'require view';
'require fs';

return view.extend({
	handleSave: null,
	handleSaveApply: null,
	handleReset: null,

	render: function() {
		const status = E('strong', {}, 'Проверка…');
		const labels = {
			running: 'Работает',
			waiting: 'Остановлен — нет активной секции Zapret2',
			stopped: 'Остановлен — проверьте журнал Forkop'
		};
		function refresh() {
			return fs.exec('/usr/libexec/forkop-zapret2-status', []).then(function(result) {
				status.textContent = result.code === 0
					? labels[(result.stdout || '').trim()] || 'Статус недоступен'
					: 'Статус недоступен';
			}).catch(function() {
				status.textContent = 'Статус недоступен';
			});
		}
		refresh();
		return E('div', {}, [
			E('h2', {}, 'Zapret2'),
			E('p', {}, ['Состояние службы: ', status]),
			E('p', {}, 'Forkop запускает Zapret2 при применении первой активной секции с этим действием и останавливает при выключении последней.'),
			E('button', { 'class': 'btn cbi-button', 'type': 'button', 'click': refresh }, 'Обновить статус')
		]);
	}
});
